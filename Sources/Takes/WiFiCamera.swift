import AppKit
import AVFoundation
import Darwin
import Vision

/// One explicitly opened, incoming RTMP stream. The stream name is not authentication.
struct WiFiEndpoint: Equatable {
    let host: String
    var port = 1935
    var server: String { "rtmp://\(host):\(port)/live" }
    static let key = "camera"
    var url: String { server + "/" + Self.key }

    static func local() -> Self? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var addresses = [String: String]()
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee, name = String(cString: item.ifa_name)
            guard name.hasPrefix("en"), item.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = item.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if isPrivate(ip) { addresses[name] = ip }
        }
        return addresses.sorted { $0.key < $1.key }.first.map { Self(host: $0.value) }
    }

    static func isPrivate(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 != nil }), let second = parts[1] else { return false }
        return parts[0] == 10 || (parts[0] == 192 && second == 168) || (parts[0] == 172 && (16...31).contains(second))
    }
}

/// Sony streams landscape pixels even on its side. MOV angles are counterclockwise.
enum WiFiRotation: Int, CaseIterable, Sendable {
    case horizontal = 0, left = 90, right = -90
    // Vision measures face roll, not camera tilt. Ignore ambiguous angles and normal head movement.
    static func correction(roll: Double) -> Self? {
        allCases.first { abs(roll * 180 / .pi + Double($0.rawValue)) <= 25 }
    }

    static func detect(_ image: CGImage) -> Self? {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let faces = (request.results ?? []).filter { $0.confidence >= 0.65 && $0.boundingBox.width >= 0.08 }
        guard faces.count == 1, let angle = faces.first?.roll else { return nil }
        return correction(roll: angle.doubleValue)
    }

    struct Votes {
        private var previous: WiFiRotation?
        mutating func add(_ turn: WiFiRotation?) -> WiFiRotation? {
            defer { previous = turn }
            return turn == previous ? turn : nil
        }
    }

    var orientation: Orientation { self == .horizontal ? .horizontal : .vertical }
    var label: String {
        switch self {
        case .horizontal: "Horizontal"
        case .left: "Vertical · Left"
        case .right: "Vertical · Right"
        }
    }
}

@MainActor @Observable
final class WiFiCamera {
    let endpoint: WiFiEndpoint
    var rotation = WiFiRotation.horizontal
    var automatic = true
    @ObservationIgnored var canRotate: () -> Bool = { false }
    @ObservationIgnored private var votes = WiFiRotation.Votes()
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var nextCheck = ContinuousClock.now
    private(set) var frame: CGImage?
    private(set) var problem: String?
    private(set) var ready = false
    private let receiver = Process()
    private let take = WiFiTake()
    private let ffmpeg: String
    @ObservationIgnored private var lastPicture: ContinuousClock.Instant?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored var connected: ((String) -> Void)?
    @ObservationIgnored var lost: (() -> Void)?

    init(endpoint: WiFiEndpoint) throws {
        guard let bin = Setup.tool("ffmpeg") else { throw RecorderError("Click Finish setup to install ffmpeg first.") }
        self.endpoint = endpoint
        ffmpeg = bin
    }

    // Show each 25/30 fps picture as it arrives, every other one at 50/60. A fixed fps filter
    // waits for future frames. Leave room for the Sony’s millisecond timestamp rounding.
    static let previewFilter = "select='isnan(prev_selected_t)+gte(t-prev_selected_t,0.03)',scale=640:360:flags=fast_bilinear"

    /// The first pipe carries the original packets. Only the small viewfinder gets decoded.
    func listen() throws {
        let packets = Pipe(), pictures = Pipe()
        receiver.executableURL = URL(fileURLWithPath: ffmpeg)
        receiver.standardInput = FileHandle.nullDevice
        receiver.standardOutput = packets
        receiver.standardError = pictures
        // The ZV-E10 II sends about two seconds of AAC before its first picture (2026-12-17).
        // Give ffmpeg time to find both tracks before it maps them, even on a high-bitrate feed.
        receiver.arguments = ["-nostdin", "-loglevel", "quiet", "-listen", "1", "-timeout", "180",
                              "-protocol_whitelist", "rtmp,tcp", "-analyzeduration", "7000000", "-probesize", "12000000",
                              // Use the Mac’s video decoder when available. Keep software decoding as a fallback.
                              "-hwaccel", "auto", "-threads", "2", "-filter_threads", "1", "-fpsprobesize", "5", "-flags", "low_delay",
                              "-f", "flv", "-i", endpoint.url,
                              "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", "-flvflags", "no_duration_filesize+no_metadata",
                              "-flush_packets", "1", "-f", "flv", "pipe:1",
                              "-an", "-vf", Self.previewFilter,
                              "-fps_mode", "passthrough", "-flush_packets", "1", "-pix_fmt", "bgra", "-threads", "1", "-f", "rawvideo", "pipe:2"]
        try receiver.run()
        Task.detached(priority: .userInitiated) { [weak self, take] in
            do {
                try await take.receive(packets.fileHandleForReading)
                await self?.ended(nil)
            } catch { await self?.ended(error.localizedDescription) }
        }
        // Drain the preview even when the UI is busy. A blocked pipe would stall the recording too.
        let (frames, sender) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
        Task.detached(priority: .userInitiated) {
            defer { sender.finish() }
            let pipe = pictures.fileHandleForReading
            while let data = try? pipe.exactly(640 * 360 * 4) {
                if case .terminated = sender.yield(data) { break }
            }
        }
        Task { [weak self] in
            for await data in frames {
                guard let self, watchdog?.isCancelled == false else { return }
                show(data)
            }
        }
        let start = ContinuousClock.now
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if let last = lastPicture {
                    if last.duration(to: .now) > .seconds(6) { ended("The Wi-Fi camera stopped sending video."); return }
                } else if start.duration(to: .now) > .seconds(180) {
                    ended("No camera connected. Open Wi-Fi Camera to try again."); return
                }
            }
        }
    }

    private func show(_ data: Data) {
        guard problem == nil, let provider = CGDataProvider(data: data as CFData) else { return }
        frame = CGImage(width: 640, height: 360, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 640 * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        if !ready, frame != nil {
            ready = true
            connected?(endpoint.server)
        }
        let now = ContinuousClock.now
        lastPicture = now
        guard now >= nextCheck, !checking, let frame else { return }
        nextCheck = now.advanced(by: .milliseconds(400))
        guard automatic, canRotate() else { votes = .init(); return }
        // Never delay a preview frame for Vision. Only one small image is in flight.
        checking = true
        Task { [weak self] in
            let suggestion = await Task.detached(priority: .utility) { WiFiRotation.detect(frame) }.value
            guard let self else { return }
            checking = false
            guard ready, automatic, canRotate() else { votes = .init(); return }
            if let turn = votes.add(suggestion), turn != rotation { rotation = turn }
        }
    }

    private func ended(_ message: String?) {
        guard problem == nil else { return }
        problem = message ?? (frame == nil ? "Could not connect. Check the address, camera audio and H.264 video, then try again." : "Wi-Fi camera disconnected.")
        close()
        lost?()
    }

    func close() {
        watchdog?.cancel()
        ready = false
        frame = nil
        // The listener blocks in accept before a camera connects. It owns no recording file.
        if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) }
        Task { await take.cancelStart() }
    }

    func start(_ url: URL) async throws -> Date {
        guard ready else { throw RecorderError("Wait for the Wi-Fi camera picture before recording.") }
        return try await take.start(url)
    }

    func cancelStart() { Task { await take.cancelStart() } }
    func stop() async -> Bool { await take.finish(ffmpeg: ffmpeg, rotation: rotation) }
}

private extension FileHandle {
    func exactly(_ count: Int) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let part = try read(upToCount: count - data.count), !part.isEmpty else { return nil }
            data.append(part)
        }
        return data
    }
}

/// ffmpeg emits FLV: a 13-byte file header, then tags (11-byte header, payload, 4-byte size).
/// Keep only H.264 and AAC configuration between takes. Never write preview footage to disk.
actor WiFiTake {
    private var header = Data(), video = Data(), audio = Data()
    private var waiting: CheckedContinuation<Date, Error>?
    var awaitingKeyframe: Bool { waiting != nil }
    private var timeout: Task<Void, Never>?
    private var destination: URL?
    private var file: FileHandle?
    private var receivedAudio = false
    private var ended = false

    nonisolated func receive(_ input: FileHandle) async throws {
        do {
            guard let header = try input.exactly(13) else { await end(); return }
            try await begin(header)
            while var tag = try input.exactly(11) {
                let size = tag[1...3].reduce(0) { ($0 << 8) | Int($1) }
                guard let payload = try input.exactly(size + 4) else { break }
                tag.append(payload)
                try await append(tag)
            }
        } catch { await end(error); throw error }
        await end()
    }

    private func end(_ error: Error = RecorderError("Wi-Fi camera disconnected.")) {
        ended = true
        cancelStart(error)
    }

    func begin(_ data: Data) throws {
        guard data.count == 13, data.starts(with: "FLV".utf8), data[8] == 9 else { throw RecorderError("Invalid Wi-Fi camera stream.") }
        header = data
    }

    func append(_ tag: Data) throws {
        guard tag.count >= 17, tag[0] == 9 || tag[0] == 8 else { return }
        let picture = tag[0] == 9
        guard picture ? tag[11] & 15 == 7 : tag[11] >> 4 == 10 else {
            throw RecorderError("Set the Wi-Fi camera to H.264 video and AAC audio.")
        }
        if tag[12] == 0 {
            guard tag.count <= 65536 else { throw RecorderError("Invalid camera settings.") }
            if picture { video = tag } else { audio = tag }
            return
        }
        guard tag[12] == 1 else { return }
        if let waiting, let destination, picture, tag[11] == 0x17, !video.isEmpty, !audio.isEmpty {
            let raw = destination.appendingPathExtension("flv")
            try (header + video + audio + tag).write(to: raw, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: raw)
            try handle.seekToEnd()
            file = handle
            self.waiting = nil
            timeout?.cancel()
            waiting.resume(returning: Date())
        } else if let file {
            try file.write(contentsOf: tag)
            if !picture { receivedAudio = true }
        }
    }

    func start(_ url: URL) async throws -> Date {
        try Task.checkCancellation()
        guard !ended, destination == nil else { throw RecorderError("Reconnect the Wi-Fi camera first.") }
        destination = url
        receivedAudio = false
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            timeout = Task {
                do { try await Task.sleep(for: .seconds(CameraRecorder.startLimit)) } catch { return }
                cancelStart(RecorderError("No complete frame arrived. Check the camera and try again."))
            }
        }
    }

    func cancelStart(_ error: Error = CancellationError()) {
        guard let waiting else { return }
        self.waiting = nil
        timeout?.cancel()
        destination = nil
        waiting.resume(throwing: error)
    }

    func finish(ffmpeg: String, rotation: WiFiRotation = .horizontal) async -> Bool {
        cancelStart()
        guard let file, let url = destination else { return false }
        self.file = nil
        destination = nil
        let raw = url.appendingPathExtension("flv")
        do { try file.close() } catch { return false }
        guard receivedAudio else { return false }
        // Wrap, don't encode. Keep the original in the capture folder if the disk fills up.
        return await Task.detached {
            let turn = rotation == .horizontal ? [] : ["-display_rotation:v:0", String(rotation.rawValue)]
            let ok = Setup.run(ffmpeg, ["-nostdin", "-v", "error", "-n"] + turn + ["-f", "flv", "-i", raw.path,
                                       "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", url.path]).0
            guard ok else { return false }
            try? FileManager.default.removeItem(at: raw)
            return true
        }.value
    }
}
