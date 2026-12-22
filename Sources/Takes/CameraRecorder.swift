import AVFoundation
import Combine

/// Mic level in its own object: views that watch the camera do not redraw 12 times a second.
final class MicMeter: ObservableObject {
    @Published var level: Float = 0  // 0...1
}

enum Orientation: String, CaseIterable, Identifiable, Codable, Sendable {
    case horizontal = "16:9", vertical = "9:16"
    var id: String { rawValue }
}

/// Camera + mic into one .mov (HEVC). Owns the preview session.
///
/// Vertical: if the camera has a native portrait format (MacBook camera does), use it. The iPhone
/// (Continuity Camera) only sends landscape frames. Held upright, its frames lie on their side:
/// the take is turned upright (a transform in the file) and keeps 1080 real pixels across. Held
/// sideways, the encoder center-crops the tallest landscape format to 1080x1920 (about 810 real
/// pixels across, scaled up). No extra CPU pass either way.
///
/// Video is HEVC at a set bitrate: the encoder's default (about 7 Mbit/s at 1080p) lost detail
/// that each edit then lost again (2026-10-01).
final class CameraRecorder: NSObject, ObservableObject {
    let session = AVCaptureSession()
    @Published var videoDevices: [CaptureSource] = []
    @Published var audioDevices: [CaptureSource] = []
    /// What is active now. Set through chooseVideo/chooseAudio from the UI so the choice is remembered.
    @Published private(set) var videoID: String? { didSet { if videoID != oldValue { persistAndConfigure() } } }
    @Published private(set) var audioID: String? { didSet { if audioID != oldValue { persistAndConfigure() } } }
    /// What you picked last. Kept even while that device is unplugged, and switched back to when it
    /// reappears (the iPhone and wireless mics often connect a few seconds after launch).
    private var preferredVideo = UserDefaults.standard.string(forKey: "video")
    private var preferredAudio = UserDefaults.standard.string(forKey: "audio")
    @Published var orientation: Orientation = .horizontal {
        didSet { if orientation != oldValue { persistAndConfigure() } }
    }
    let meter = MicMeter()
    @Published var permissionProblem: String?
    /// Portrait cut from a landscape shot, not an upright phone's rotated frames.
    @Published private(set) var previewCropsToVertical = false
    /// Degrees the preview turns so an upright iPhone shows upright (0, 90 or 270).
    @Published private(set) var previewRotation: CGFloat = 0
    @Published private(set) var formatDescription = ""
    /// Camera and mic off (light off) until you turn them back on or hit Record.
    /// The app opens this way: the camera costs the most, and you often open it only to review.
    @Published private(set) var paused = true
    /// Off because nothing shows it: a file plays over it, or the window is hidden. Not your choice,
    /// so the UI still says "live". It comes back by itself.
    private(set) var held = false
    /// Whether the session runs now (main thread's view of it).
    private var live = false

    /// Every session call runs here. A preview layer also lets go of the session here (see PreviewView).
    static let queue = DispatchQueue(label: "takes.camera")
    private var queue: DispatchQueue { Self.queue }
    private let outputLock = NSLock()
    private var movieOutput = AVCaptureMovieFileOutput()
    private var output: AVCaptureMovieFileOutput { outputLock.withLock { movieOutput } }
    private var movieSettings: [String: Any] = [:]
    private var movieRotation: CGFloat = 0
    struct FileRecording {
        let start: (URL, AVCaptureFileOutputRecordingDelegate) -> Void
        let stop: () -> Void
    }
    private let fileRecording: FileRecording?
    private let deadline: RecorderDeadline
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var startCont: CheckedContinuation<Date, Error>?
    private var stopWaiters: [(Bool) -> Void] = []
    private var recordingDelegate: TakeDelegate?
    private var stopping = false
    private var lastFileFinished = true
    private var levelTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var ready = false
    /// Which way up the camera is (an iPhone can be turned while Takes runs).
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?

    /// HEVC bitrate for a 1080p take (bits per second). Scaled by pixel count for other sizes.
    static let bitrate1080 = 20_000_000

    override convenience init() { self.init(fileRecording: nil) }

    init(fileRecording: FileRecording?, deadline: @escaping RecorderDeadline = scheduleRecorderDeadline) {
        self.fileRecording = fileRecording
        self.deadline = deadline
        super.init()
        let d = UserDefaults.standard
        orientation = Orientation(rawValue: d.string(forKey: "orientation") ?? "") ?? .horizontal
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in self?.refreshDevices()
            })
        }
    }

    func boot() async {
        let cam = await AVCaptureDevice.requestAccess(for: .video)
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        let found = await withCheckedContinuation { c in Self.discovery.async { c.resume(returning: Self.look()) } }
        await MainActor.run {
            if !cam || !mic {
                permissionProblem = "Allow \(!cam ? "Camera" : "")\(!cam && !mic ? " and " : "")\(!mic ? "Microphone" : "") in System Settings → Privacy & Security."
            }
            ready = true
            use(found)
            configure()
            apply()
            LaunchProbe.step("camera")
        }
    }

    struct Devices {
        var video: [CaptureSource] = [], audio: [CaptureSource] = []
        var defaultVideo: String?, defaultAudio: String?
    }

    /// Device lists are made here, never on main: the first look loads AVFoundation's device
    /// plugins and took 120–230 ms, the second freeze after each launch (2026-11-06). Serial, so
    /// the newest look lands last.
    static let discovery = DispatchQueue(label: "takes.camera.devices", qos: .userInitiated)

    /// Tests swap in a fake look.
    nonisolated(unsafe) static var look: () -> Devices = discover

    nonisolated static func discover() -> Devices {
        var devices = Devices(
            video: AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external, .deskViewCamera],
                mediaType: .video, position: .unspecified).devices.map(CaptureSource.video),
            audio: AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices.map(CaptureSource.audio),
            defaultVideo: AVCaptureDevice.default(for: .video)?.uniqueID,
            defaultAudio: AVCaptureDevice.default(for: .audio)?.uniqueID)
        devices.nameSources()
        return devices
    }

    /// A camera or mic came or went: look again off main, then pick on main.
    func refreshDevices() {
        Self.discovery.async { [weak self] in
            let found = Self.look()
            DispatchQueue.main.async { self?.use(found) }
        }
    }

    private func use(_ found: Devices) {
        videoDevices = found.video
        audioDevices = found.audio
        if output.isRecording { return }
        if let p = preferredVideo, videoDevices.contains(where: { $0.uniqueID == p }) {
            videoID = p
        } else if !videoDevices.contains(where: { $0.uniqueID == videoID }) {
            videoID = found.defaultVideo ?? videoDevices.first?.uniqueID
        }
        if let p = preferredAudio, audioDevices.contains(where: { $0.uniqueID == p }) {
            audioID = p
        } else if !audioDevices.contains(where: { $0.uniqueID == audioID }) {
            audioID = found.defaultAudio ?? audioDevices.first?.uniqueID
        }
    }

    func chooseVideo(_ id: String?) {
        preferredVideo = id
        UserDefaults.standard.set(id, forKey: "video")
        videoID = id
    }

    func chooseAudio(_ id: String?) {
        preferredAudio = id
        UserDefaults.standard.set(id, forKey: "audio")
        audioID = id
    }

    private func persistAndConfigure() {
        UserDefaults.standard.set(orientation.rawValue, forKey: "orientation")
        if ready { configure() }
    }

    struct Plan {
        let format: AVCaptureDevice.Format
        /// The size the encoder writes, in the camera's frame (before `rotate`). Nil: the format's.
        let size: CMVideoDimensions?
        /// Degrees the take is turned in the file (0, 90 or 270).
        let rotate: CGFloat
        let label: String
    }

    /// `upright`: the angle that turns the camera's frames upright (90 or 270 for an iPhone held
    /// upright, 0 when held sideways).
    static func plan(for device: AVCaptureDevice, _ o: Orientation, upright: CGFloat = 0) -> Plan? {
        plan(formats: device.formats, o, upright: upright)
    }

    static func plan(formats all: [AVCaptureDevice.Format], _ o: Orientation, upright: CGFloat) -> Plan? {
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        }
        let formats = all.filter { f in
            f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 29 }
        }
        let landscape = formats.filter { dims($0).width > dims($0).height }
        switch o {
        case .vertical:
            if let native = formats.filter({ dims($0).height > dims($0).width })
                .max(by: { dims($0).height < dims($1).height }) {
                let d = dims(native)
                return Plan(format: native, size: nil, rotate: 0, label: "\(d.width)×\(d.height) native")
            }
            guard let tall = landscape.max(by: { dims($0).height < dims($1).height }) else { return nil }
            let d = dims(tall)
            if upright == 90 || upright == 270 {
                // Frames on their side: the long side is his height. Crop the short side to 9:16.
                let across = min(d.height, Int32((Double(d.width) * 9 / 16).rounded()) & ~1)
                return Plan(format: tall, size: CMVideoDimensions(width: d.width, height: across), rotate: upright,
                            label: "\(across)×\(d.width), iPhone upright")
            }
            return Plan(format: tall, size: CMVideoDimensions(width: 1080, height: 1920), rotate: 0,
                        label: "1080×1920, cropped from \(d.width)×\(d.height)")
        case .horizontal:
            let wide = landscape.filter { abs(Double(dims($0).width) / Double(dims($0).height) - 16.0 / 9) < 0.02 }
            guard let best = (wide.isEmpty ? landscape : wide).max(by: { dims($0).width < dims($1).width })
            else { return nil }
            let d = dims(best)
            return Plan(format: best, size: nil, rotate: 0, label: "\(d.width)×\(d.height)")
        }
    }

    private func configure() {
        let vID = videoID, aID = audioID, o = orientation
        queue.async { [self] in
            let output = self.output
            guard !output.isRecording else { return }
            session.beginConfiguration()
            if let i = videoInput { session.removeInput(i); videoInput = nil }
            if let i = audioInput { session.removeInput(i); audioInput = nil }
            var plan: Plan?
            var device: AVCaptureDevice?
            if let id = vID, let dev = AVCaptureDevice(uniqueID: id),
               let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) {
                session.addInput(input); videoInput = input
                watchRotation(of: dev)
                plan = Self.plan(for: dev, o, upright: rotation?.videoRotationAngleForHorizonLevelCapture ?? 0)
                device = dev
            }
            if let id = aID, let dev = AVCaptureDevice(uniqueID: id),
               let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) {
                session.addInput(input); audioInput = input
            }
            if !session.outputs.contains(output), session.canAddOutput(output) { session.addOutput(output) }
            var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc]
            if let size = plan?.size {
                settings[AVVideoWidthKey] = size.width
                settings[AVVideoHeightKey] = size.height
                settings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspectFill
            }
            if let plan {
                let d = plan.size ?? CMVideoFormatDescriptionGetDimensions(plan.format.formatDescription)
                settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Self.bitrate(d)]
            }
            movieSettings = settings
            movieRotation = plan?.rotate ?? 0
            applyFileSettings(to: output)
            session.commitConfiguration()
            // On macOS, setting activeFormat after the session is configured wins over the preset.
            if let dev = device, let plan, (try? dev.lockForConfiguration()) != nil {
                dev.activeFormat = plan.format
                if plan.format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
                    let thirty = CMTime(value: 1, timescale: 30)
                    dev.activeVideoMinFrameDuration = thirty
                    dev.activeVideoMaxFrameDuration = thirty
                }
                dev.unlockForConfiguration()
            }
            let turn = plan?.rotate ?? 0
            let crop = Self.cropsLandscape(size: plan?.size, rotate: turn)
            let label = plan?.label ?? ""
            DispatchQueue.main.async {
                if self.previewRotation != turn { self.previewRotation = turn }
                if self.previewCropsToVertical != crop { self.previewCropsToVertical = crop }
                if self.formatDescription != label { self.formatDescription = label }
            }
        }
    }

    static func cropsLandscape(size: CMVideoDimensions?, rotate: CGFloat) -> Bool {
        guard let size else { return false }
        return rotate == 0 && size.height > size.width
    }

    static func bitrate(_ d: CMVideoDimensions) -> Int {
        Int(Double(bitrate1080) * Double(d.width) * Double(d.height) / (1920 * 1080))
    }

    private func applyFileSettings(to output: AVCaptureMovieFileOutput) {
        guard let conn = output.connection(with: .video) else { return }
        output.setOutputSettings(movieSettings, for: conn)
        // Store the turn as a transform and leave the frames as the camera sent them.
        if conn.isVideoRotationAngleSupported(movieRotation) { conn.videoRotationAngle = movieRotation }
    }

    private func resetFileOutput() {
        guard fileRecording == nil else { return }
        let old = output
        let next = AVCaptureMovieFileOutput()
        session.beginConfiguration()
        if session.outputs.contains(old) { session.removeOutput(old) }
        if session.canAddOutput(next) { session.addOutput(next); applyFileSettings(to: next) }
        session.commitConfiguration()
        outputLock.withLock { movieOutput = next }
    }

    /// Follows which way up the camera is. Turning an iPhone between upright and sideways sets the
    /// take up again (not during a take). Runs on the camera queue.
    private func watchRotation(of device: AVCaptureDevice) {
        if rotation?.device == device { return }
        rotationWatch = nil
        let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotation = r
        rotationWatch = r.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.configure() }
        }
    }

    func setPaused(_ on: Bool) {
        guard on != paused, !output.isRecording else { return }
        paused = on
        apply()
    }

    /// Stops the camera while nothing shows it, and starts it again when something does.
    func hold(_ on: Bool) {
        guard on != held else { return }
        if on && output.isRecording { return }
        held = on
        apply()
    }

    /// Runs the session (and the 12 Hz mic level) only when you want it and it is on screen.
    private func apply() {
        guard ready else { return }
        let run = !paused && !held
        guard run != live else { return }
        live = run
        levelTimer?.invalidate()
        levelTimer = nil
        meter.level = 0
        if run {
            let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.pollLevel() }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)
            levelTimer = t
        }
        queue.async { [self] in run ? session.startRunning() : session.stopRunning() }
    }

    /// Turns the camera back on and waits until it delivers frames, so a take never starts black.
    /// True when it was off. startRunning blocks the camera queue until the session runs, so a hop
    /// through the queue waits as long as the camera needs: an iPhone can take longer than the
    /// 2 seconds the old poll gave it.
    @discardableResult
    func resume() async -> Bool {
        guard paused || held else { return false }
        paused = false
        held = false
        apply()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.async { c.resume() } }
        try? await Task.sleep(for: .milliseconds(400))  // exposure settles
        return true
    }

    private func pollLevel() {
        if !live { return }
        // averagePowerLevel is dB (-160...0). Map roughly -50dB...0dB to 0...1.
        let db = output.connection(with: .audio)?.audioChannels.first?.averagePowerLevel ?? -160
        let v = max(0, min(1, (db + 50) / 50))
        let next = meter.level * 0.5 + v * 0.5
        if abs(next - meter.level) > 0.005 { meter.level = next }
    }

    /// How long a start may take before it counts as failed. The first frame normally comes in
    /// well under a second; a camera or mic that stopped sending (AirPods switching, iPhone
    /// dropping) never sends it, and without a limit the app would wait forever.
    static let startLimit: TimeInterval = 8
    static let stopLimit: TimeInterval = 5

    /// Starts writing; returns when the first frame hits the file.
    func startRecording(to url: URL) async throws -> Date {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Date, Error>) in
            queue.async { [self] in
                guard recordingDelegate == nil else {
                    cont.resume(throwing: RecorderError("The previous camera take is still finishing.")); return
                }
                guard fileRecording != nil || (videoInput != nil && output.connection(with: .video) != nil) else {
                    cont.resume(throwing: RecorderError("No camera selected.")); return
                }
                let delegate = TakeDelegate(camera: self)
                let id = delegate.id
                recordingDelegate = delegate
                startCont = cont
                lastFileFinished = true
                deadline(Self.startLimit, queue) { [weak self] in
                    guard let self, recordingDelegate?.id == id else { return }
                    failStart(RecorderError("The camera or mic sent nothing, so the take did not start. "
                                            + "Check the camera and mic, then record again."))
                }
                if let fileRecording { fileRecording.start(url, delegate) }
                else { output.startRecording(to: url, recordingDelegate: delegate) }
            }
        }
    }

    /// Gives up on a start that has not begun yet (Record pressed again, or the time limit).
    func cancelStart() {
        queue.async { [self] in failStart(CancellationError()) }
    }

    /// On `queue`. Ends a waiting start with an error; does nothing once the take has begun.
    private func failStart(_ error: Error) {
        guard let c = startCont else { return }
        startCont = nil
        requestFileStop()
        c.resume(throwing: error)
    }

    func stopRecording() async -> Bool {
        await withCheckedContinuation { cont in stopRecording { cont.resume(returning: $0) } }
    }

    /// The callback runs on the camera queue.
    func stopRecording(_ finished: @escaping (Bool) -> Void) {
        queue.async { [self] in
            // isRecording can be false while the file is still opening or being finalized.
            guard recordingDelegate != nil else { finished(lastFileFinished); return }
            stopWaiters.append(finished)
            requestFileStop()
        }
    }

    private func requestFileStop() {
        guard !stopping, let id = recordingDelegate?.id else { return }
        stopping = true
        deadline(Self.stopLimit, queue) { [weak self] in
            guard let self, recordingDelegate?.id == id else { return }
            resetFileOutput()
            finishFile(false, error: RecorderError("The camera recording did not finish."))
        }
        if let fileRecording { fileRecording.stop() }
        else { output.stopRecording() }
    }

    private func didStart(_ id: UUID, at time: Date) {
        queue.async { [self] in
            guard recordingDelegate?.id == id else { return }
            startCont?.resume(returning: time)
            startCont = nil
        }
    }

    private func didFinish(_ id: UUID, error: Error?) {
        queue.async { [self] in
            guard recordingDelegate?.id == id else { return }
            let finished = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
            finishFile(finished, error: error)
        }
    }

    private func finishFile(_ finished: Bool, error: Error?) {
        let start = startCont
        startCont = nil
        recordingDelegate = nil
        stopping = false
        lastFileFinished = finished
        let waiters = stopWaiters
        stopWaiters.removeAll()
        start?.resume(throwing: error ?? RecorderError("Camera failed to start."))
        for waiter in waiters { waiter(finished) }
    }

    /// A callback from the output we discarded must not end the next take.
    private final class TakeDelegate: NSObject, AVCaptureFileOutputRecordingDelegate {
        let id = UUID()
        weak var camera: CameraRecorder?

        init(camera: CameraRecorder) { self.camera = camera }

        func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                        from connections: [AVCaptureConnection]) {
            camera?.didStart(id, at: Date())
        }

        func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                        from connections: [AVCaptureConnection], error: Error?) {
            camera?.didFinish(id, error: error)
        }
    }
}

typealias RecorderDeadline = (TimeInterval, DispatchQueue, @escaping @Sendable () -> Void) -> Void

func scheduleRecorderDeadline(_ seconds: TimeInterval, _ queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
    queue.asyncAfter(deadline: .now() + seconds, execute: work)
}

struct RecorderError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
