import AppKit
import ScreenCaptureKit

/// One display into its own .mov (HEVC, 60fps, mic included for waveform sync). The pointer is left
/// out and drawn back from the cursor log (CursorLog.swift) when the arrow can be drawn, else kept in.
/// The Takes window itself is excluded, so the script never shows up in the screen file.
final class ScreenRecorder: NSObject, ObservableObject, SCStreamDelegate, SCRecordingOutputDelegate, SCStreamOutput {
    struct Display: Identifiable, Hashable { let id: CGDirectDisplayID; let name: String }
    /// One app window to record instead of a whole display (the screen pill, 2026-10-14).
    struct Window: Identifiable, Hashable { let id: CGWindowID; let app: String; let title: String }

    @Published var displays: [Display] = []
    @Published var displayID: CGDirectDisplayID? {
        didSet { UserDefaults.standard.set(displayID.map { Int($0) }, forKey: "display") }
    }

    /// The windows you can pick, newest list from `refreshWindows`.
    @Published var windows: [Window] = []
    /// Record this window alone; nil records the display. Not saved: windows come and go.
    @Published var windowID: CGWindowID?

    struct StreamRecording {
        let start: (@escaping (Error?) -> Void) -> Void
        let stop: (@escaping (Error?) -> Void) -> Void
    }

    private struct Capture {
        let native: StreamRecording
        let stream: SCStream?
        let recording: SCRecordingOutput?
        let log: CursorLog?
        let id = UUID()
        var start: CheckedContinuation<Date, Error>?
        var stop: [CheckedContinuation<Bool, Never>] = []
        var recordingFinished: Bool?
        var finalizing = false
    }

    private enum Source {
        case take(UUID), stream(SCStream), recording(SCRecordingOutput)

        func matches(_ capture: Capture) -> Bool {
            switch self {
            case .take(let id): return capture.id == id
            case .stream(let stream): return capture.stream === stream
            case .recording(let output): return capture.recording === output
            }
        }
    }

    private var capture: Capture?
    private let lock = NSLock()
    private let deadline: RecorderDeadline
    var hasActiveCapture: Bool { lock.withLock { capture != nil } }
    static let startLimit: TimeInterval = 8
    static let stopLimit: TimeInterval = 5
    static let recordingCallbackGrace: TimeInterval = 3
    /// The take being recorded notes shortcuts (the pill's ⌨, KeyLog.swift).
    @Published var keysLive = false
    private let frames = DispatchQueue(label: "takes.screen.frames", qos: .utility)

    override convenience init() { self.init(deadline: scheduleRecorderDeadline) }

    init(deadline: @escaping RecorderDeadline) {
        self.deadline = deadline
        super.init()
        let saved = UserDefaults.standard.integer(forKey: "display")
        displayID = saved == 0 ? nil : CGDirectDisplayID(saved)
    }

    @MainActor
    func refreshDisplays() {
        let found = NSScreen.screens.compactMap { s -> Display? in
            guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return Display(id: CGDirectDisplayID(n.uint32Value), name: s.localizedName)
        }
        // Runs on every ⌘-Tab back: an equal list must not redraw the stage.
        if found != displays { displays = found }
        if !displays.contains(where: { $0.id == displayID }) { displayID = displays.first?.id }
    }

    /// The app windows on screen, for the pill's menu. Takes' own windows are left out.
    @MainActor
    func refreshWindows() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
        let found = Self.pickable(content.windows).map {
            Window(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "", title: $0.title ?? "")
        }
        if found != windows { windows = found }
        if let w = windowID, !found.contains(where: { $0.id == w }) { windowID = nil }
    }

    /// Normal windows of other apps, big enough to show, with a name to pick them by.
    static func pickable(_ all: [SCWindow]) -> [SCWindow] {
        all.filter { w in
            w.windowLayer == 0 && w.frame.width >= 200 && w.frame.height >= 150
                && w.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier
                && !(w.owningApplication?.applicationName ?? "").isEmpty
        }
    }

    func startRecording(to url: URL, micID: String?) async throws -> Date {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let filter: SCContentFilter
        let area: CGRect, picked: CGWindowID?
        if let id = windowID, let window = content.windows.first(where: { $0.windowID == id }) {
            filter = SCContentFilter(desktopIndependentWindow: window)
            area = window.frame; picked = id
        } else {
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
            else { throw RecorderError("No display found.") }
            let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            area = CGDisplayBounds(display.displayID); picked = nil
        }

        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        // 2026-10-30: Takes draws the pointer from the cursor log (render_edit, the stage), so the
        // video leaves it out. No arrow to draw it with: the video keeps it, as before.
        let (arrow, keys) = await MainActor.run { (CursorLog.arrow(), KeyLog.on && KeyLog.allowed) }
        try Task.checkCancellation()
        config.showsCursor = arrow == nil
        config.queueDepth = 6
        config.capturesAudio = false
        if let micID {
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = micID
        }

        let rc = SCRecordingOutputConfiguration()
        rc.outputURL = url
        rc.outputFileType = .mov
        rc.videoCodecType = .hevc
        let recording = SCRecordingOutput(configuration: rc, delegate: self)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addRecordingOutput(recording)
        // 2026-10-30: the cursor log. The frames come here too, only for the first one's time: the
        // .mov starts at that frame, so the log's clock does too.
        let map = CursorMap(area: area, mainHeight: Double(CGDisplayBounds(CGMainDisplayID()).height),
                            size: CGSize(width: config.width, height: config.height))
        let log = CursorLog(video: url, map: map, source: picked == nil ? "display" : "window",
                            scale: Double(scale), fps: 60, windowID: picked, arrow: arrow, keys: keys)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
        return try await startRecording(StreamRecording(
            start: { completion in stream.startCapture { completion($0) } },
            stop: { completion in stream.stopCapture { completion($0) } }),
            stream: stream, recording: recording, log: log)
    }

    func startRecording(_ native: StreamRecording, stream: SCStream? = nil,
                        recording: SCRecordingOutput? = nil, log: CursorLog? = nil) async throws -> Date {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { cont in
            let take = Capture(native: native, stream: stream, recording: recording, log: log, start: cont)
            let refused: Error? = lock.withLock {
                if Task.isCancelled { return CancellationError() }
                guard capture == nil else { return RecorderError("The previous screen take is still finishing.") }
                capture = take
                return nil
            }
            if let refused { cont.resume(throwing: refused); return }
            let id = take.id
            let source = Source.take(id)
            log?.onKeys = { [weak self] on in
                guard let self, lock.withLock({ self.capture?.id == id && self.capture?.finalizing == false }) else { return }
                self.keysLive = on
            }
            log?.start()
            deadline(Self.startLimit, .global()) { [weak self] in
                self?.resumeStart(.failure(RecorderError("The screen recording did not start. Check Screen Recording access, then try again.")), from: source)
            }
            native.start { [weak self] error in
                guard let self else { return }
                if let error { resumeStart(.failure(error), from: source); return }
                // Safety net in case the recording callback never arrives.
                deadline(Self.recordingCallbackGrace, .global()) { [weak self] in
                    self?.resumeStart(.success(Date()), from: source)
                }
            }
        }
    }

    func stopRecording() async -> Bool {
        await withCheckedContinuation { cont in
            let take = lock.withLock { () -> Capture? in
                guard let take = capture else { cont.resume(returning: true); return nil }
                capture?.stop.append(cont)
                return take.stop.isEmpty ? take : nil
            }
            guard let take else { return }
            let source = Source.take(take.id)
            deadline(Self.stopLimit, .global()) { [weak self] in
                self?.resumeStop(false, from: source)
            }
            let recordingFinished = take.recordingFinished
            take.native.stop { [weak self] error in
                if let finished = recordingFinished {
                    self?.resumeStop(finished, from: source)
                } else if error != nil {
                    self?.resumeStop(false, from: source)
                }
            }
        }
    }

    /// Gives up on a start that has not begun yet (Record pressed again while "Starting…").
    func cancelStart() { resumeStart(.failure(CancellationError())) }

    private func resumeStart(_ r: Result<Date, Error>, from source: Source? = nil) {
        let c = lock.withLock { () -> CheckedContinuation<Date, Error>? in
            guard let capture, !capture.finalizing, source?.matches(capture) != false else { return nil }
            defer { self.capture?.start = nil }
            return capture.start
        }
        c?.resume(with: r)
    }

    private func resumeStop(_ finished: Bool, from source: Source) {
        let ended = lock.withLock { () -> Capture? in
            guard let capture, !capture.finalizing, source.matches(capture) else { return nil }
            guard !capture.stop.isEmpty else {
                if capture.recordingFinished != true { self.capture?.recordingFinished = finished }
                return nil
            }
            self.capture?.finalizing = true
            return capture
        }
        guard let ended else { return }
        // Drops the old stream and its output. Its callbacks carry the old identity even if
        // ScreenCaptureKit sends them after the next stream has started.
        Task { @MainActor [self] in
            ended.log?.finish()
            let completed = lock.withLock {
                defer { self.capture = nil }
                return self.capture
            }
            keysLive = false
            completed?.start?.resume(throwing: CancellationError())
            for waiter in completed?.stop ?? [] { waiter.resume(returning: finished) }
        }
    }

    /// Only the first complete frame matters: its time is 0 in the .mov and in the cursor log.
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let log = lock.withLock({ () -> CursorLog? in
            guard let capture, !capture.finalizing, capture.stream === stream else { return nil }
            return capture.log
        }) else { return }
        guard let info = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        log.frame(at: CMSampleBufferGetPresentationTimeStamp(sb).seconds)
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        resumeStart(.success(Date()), from: .recording(recordingOutput))
    }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { resumeStop(true, from: .recording(recordingOutput)) }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        let source = Source.recording(recordingOutput)
        resumeStart(.failure(error), from: source); resumeStop(false, from: source)
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let source = Source.stream(stream)
        resumeStart(.failure(error), from: source); resumeStop(false, from: source)
    }
}
