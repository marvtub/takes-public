import AVFoundation
import SwiftUI
import Testing
@testable import Takes

@MainActor struct WiFiCameraTests {
    @Test func onlyPrivateAddressesAppearInSetup() {
        for host in ["192.168.1.4", "172.16.0.5", "172.31.255.1", "10.0.0.2"] {
            #expect(WiFiEndpoint.isPrivate(host))
        }
        for host in ["0.0.0.0", "127.0.0.1", "172.32.0.1", "172.15.0.1", "192.0.2.1", "10.0.0.999", "10.0.0"] {
            #expect(!WiFiEndpoint.isPrivate(host))
        }
        #expect(WiFiEndpoint(host: "192.168.1.4").url == "rtmp://192.168.1.4:1935/live/camera")
    }

    @Test func invalidHeadersAndUnsupportedCodecsFailClosed() async throws {
        let take = WiFiTake()
        await #expect(throws: RecorderError.self) { try await take.begin(Data(repeating: 0, count: 13)) }
        var tag = Data(repeating: 0, count: 23)
        tag[0] = 9; tag[11] = 0x1c
        await #expect(throws: RecorderError.self) { try await take.append(tag) }
        tag[0] = 8; tag[11] = 0x2f
        await #expect(throws: RecorderError.self) { try await take.append(tag) }
    }

    @Test func cancelledStartsWriteNothingAndTheNextTakeStartsOnAKeyframe() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "camera.mov")
        let raw = url.appendingPathExtension("flv")
        let take = WiFiTake()
        let header = Data([70, 76, 86, 1, 5, 0, 0, 0, 9, 0, 0, 0, 0])
        func tag(_ codec: UInt8, _ type: UInt8) -> Data {
            Data([codec == 0xaf ? 8 : 9, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, codec, type, 0, 0, 0, 13])
        }
        func pending() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !(await take.awaitingKeyframe), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(await take.awaitingKeyframe)
        }
        try await take.begin(header)
        let video = tag(0x17, 0), audio = tag(0xaf, 0), key = tag(0x17, 1), delta = tag(0x27, 1)
        for packet in [video, audio, key, delta] { try await take.append(packet) }
        let first = Task { try await take.start(url) }
        try await pending()
        try await take.append(delta)
        await take.cancelStart()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        #expect(!FileManager.default.fileExists(atPath: raw.path))
        let next = Task { try await take.start(url) }
        try await pending()
        for packet in [delta, key, delta] { try await take.append(packet) }
        _ = try await next.value
        let expected = header + video + audio + key + delta
        #expect(try Data(contentsOf: raw) == expected)
        #expect(await take.finish(ffmpeg: "/usr/bin/false") == false)
        #expect(FileManager.default.fileExists(atPath: raw.path))
    }

    @Test func firstOpenCarriesTheAddressAndOnlyAWorkingAddressSkipsSetup() throws {
        let local = WiFiEndpoint(host: "192.168.1.42")
        let initial = WiFiSetupRequest(endpoint: local, lastServer: "")
        #expect(initial.endpoint == local)
        #expect(!initial.canReconnect)
        #expect(WiFiSetupRequest(endpoint: local, lastServer: local.server).canReconnect)
        #expect(!WiFiSetupRequest(endpoint: local, lastServer: "rtmp://192.168.1.43:1935/live").canReconnect)
        #expect(!WiFiSetupRequest(endpoint: nil, lastServer: local.server).canReconnect)
    }

    @Test func bothCameraModesOfferSonyButScreenOnlyDoesNot() throws {
        let camera = CameraRecorder(), screen = ScreenRecorder()
        var setup = false, connect = false
        func rows(_ mode: Mode) -> [MenuItem] {
            DevicePanel.rows(mode: mode, camera: camera, screen: screen,
                             wifi: { setup = true }, reconnect: { connect = true })
        }
        let menu = rows(.camera)
        menu.first { $0.title == "Connect Sony" }?.action?()
        #expect(connect && !setup)
        menu.first { $0.title == "Wi-Fi Camera…" }?.action?()
        #expect(setup)
        #expect(rows(.cameraScreen).contains { $0.title == "Connect Sony" })
        #expect(rows(.cameraScreen).contains { $0.title == "Wi-Fi Camera…" })
        #expect(!rows(.screen).contains { $0.title == "Connect Sony" || $0.title == "Wi-Fi Camera…" })
    }

    @Test func autoRotationNeedsTwoClearReadingsAndRejectsHeadTilts() {
        #expect(WiFiRotation.correction(roll: -91 * .pi / 180) == .left)
        #expect(WiFiRotation.correction(roll: 87 * .pi / 180) == .right)
        #expect(WiFiRotation.correction(roll: 0.1) == .horizontal)
        #expect(WiFiRotation.correction(roll: .pi / 4) == nil)
        #expect(WiFiRotation.correction(roll: .pi) == nil)
        var votes = WiFiRotation.Votes()
        #expect(votes.add(.left) == nil)
        #expect(votes.add(nil) == nil)
        #expect(votes.add(.left) == nil)
        #expect(votes.add(.right) == nil)
        #expect(votes.add(.right) == .right)
        #expect(votes.add(.horizontal) == nil)
        #expect(votes.add(.horizontal) == .horizontal)
    }

    @Test func screenOnlyReleasesWiFiAndCannotSelectIt() throws {
        guard ProcessInfo.processInfo.environment["TAKES_WIFI_LOOPBACK"] == "1" else { return }
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        let source = try WiFiCamera(endpoint: WiFiEndpoint(host: "127.0.0.1", port: Int.random(in: 20000...40000)))
        defer { source.close() }
        app.selectWiFiCamera(source)
        app.mode = .cameraScreen
        #expect(app.wifiCamera === source && app.camera.paused)
        #expect(app.lastWiFiServer.isEmpty && !app.admitRecord())
        app.mode = .screen
        #expect(app.wifiCamera == nil)
        app.selectWiFiCamera(source)
        #expect(app.wifiCamera == nil)
    }

    @Test func setupSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        for scheme in [ColorScheme.light, .dark] {
            let address = WiFiEndpoint(host: "192.168.100.142")
            let view = VStack(spacing: 10) {
                WiFiCameraSetup(endpoint: address, listening: scheme == .dark)
                WiFiCameraSetup(endpoint: address, listening: scheme == .light, connected: scheme == .light,
                                addressChanged: scheme == .dark)
                if scheme == .dark { WiFiCameraSetup(endpoint: nil) }
            }.environment(\.colorScheme, scheme)
            let image = try #require(ImageRenderer(content: view).cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appending(path: "wifi-\(scheme == .light ? "light" : "dark").png"))
        }
    }

    @Test func previewKeepsEverySonyFrameUpToThirtyPerSecond() throws {
        guard let ffmpeg = Setup.tool("ffmpeg") else { return }
        // Count frames, not wall time. Fast sources still leave room for recording.
        for (rate, expected) in [("25", 25), ("30000/1001", 30), ("60", 30)] {
            let (ok, output) = Setup.run(ffmpeg, ["-nostdin", "-v", "error", "-filter_threads", "1", "-f", "lavfi",
                "-i", "testsrc2=size=128x72:rate=\(rate):duration=1", "-vf", WiFiCamera.previewFilter,
                "-fps_mode", "passthrough", "-threads", "1", "-f", "framecrc", "pipe:1"])
            try #require(ok, "\(output)")
            #expect(output.split(separator: "\n").filter { $0.hasPrefix("0,") }.count == expected)
        }
    }

    /// Opt in to a real publisher on loopback only. No LAN, camera, microphone or user library.
    @Test(arguments: [0, 2]) func twoTakesAndDroppedFeed(videoDelay: Int) async throws {
        guard ProcessInfo.processInfo.environment["TAKES_WIFI_LOOPBACK"] == "1" else { return }
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        let doc = try #require(app.library.createSession())
        let endpoint = WiFiEndpoint(host: "127.0.0.1", port: Int.random(in: 20000...40000))
        let source = try WiFiCamera(endpoint: endpoint)
        if videoDelay > 0 { app.mode = .cameraScreen }
        app.selectWiFiCamera(source)
        try #require(app.wifiCamera === source)
        defer { source.close() }
        #expect(!app.admitRecord())
        let publisher = Process()
        publisher.executableURL = URL(fileURLWithPath: try #require(Setup.tool("ffmpeg")))
        // The ZV-E10 II starts the picture two seconds after audio. Don't fill that gap with duplicate frames.
        publisher.arguments = ["-nostdin", "-v", "error", "-re", "-itsoffset", String(videoDelay),
                               "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25",
                               "-f", "lavfi", "-i", "sine=sample_rate=48000", "-threads", "1", "-c:v", "libx264",
                               "-preset", "ultrafast", "-g", "25", "-fps_mode", "passthrough", "-c:a", "aac",
                               "-t", "40", "-flvflags", "no_metadata", "-f", "flv", endpoint.url]
        // Process.run returns before ffmpeg is listening. A probe connection would use up
        // the receiver's only client, so wait for its loopback socket without connecting.
        try await CaptureTestRig.until {
            source.problem != nil || Setup.run("/usr/sbin/lsof", ["-nP", "-a", "-c", "ffmpeg",
                "-iTCP@127.0.0.1:\(endpoint.port)", "-sTCP:LISTEN"]).0
        }
        try #require(source.problem == nil)
        try publisher.run()
        defer { if publisher.isRunning { publisher.terminate() } }
        try await CaptureTestRig.until { source.ready || source.problem != nil || !publisher.isRunning }
        try #require(source.ready, "\(source.problem ?? "No picture")")
        #expect(source.frame?.width == 640)
        #expect(app.lastWiFiServer == endpoint.server)
        #expect(source.automatic)
        app.setWiFiRotation(.left)
        #expect(!source.automatic && source.rotation == .left)
        source.rotationRows(app).first { $0.title == "Auto" }?.action?()
        #expect(source.automatic && source.rotation == .left)
        if app.mode.hasScreen, let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] {
            let view = HStack {
                VStack {
                    TakesMenuList(content: {
                        DevicePanel.cameraRows(mode: app.mode, camera: app.camera, wireless: true,
                                               choose: { _ in }, wifi: {}, reconnect: {}) + MenuDivider().items + source.rotationRows(app)
                    }, state: MenuState(), width: 270)
                    PillBubble(session: app.camera.session)
                }
                WiFiViewfinder(source: source).frame(width: 225, height: 400)
            }.padding().background(Theme.canvas).environment(app)
            let image = try #require(ImageRenderer(content: view).cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appending(path: "wifi-screen.png"))
            let controls = VStack {
                ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                    RecordPill(camera: app.camera, screen: app.screen, session: doc.url, visible: true, owner: UUID()) {
                        StagePillInput(session: doc.url, orientation: .vertical, mode: app.mode, lightsDown: false)
                    }
                    .environment(\.colorScheme, scheme)
                }
                ScreenPillView()
            }.padding().background(Theme.canvas).environment(app)
            let host = NSHostingView(rootView: controls)
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appending(path: "wifi-controls.png"))
        }
        for index in 1...2 {
            let turn: WiFiRotation = app.mode.hasScreen ? (index == 1 ? .left : .right) : .horizontal
            app.setWiFiRotation(turn)
            try #require(app.admitRecord())
            app.setWiFiRotation(nil)
            app.setWiFiRotation(.horizontal)
            #expect(!source.automatic && source.rotation == turn)
            try await CaptureTestRig.until { app.phase.isRolling || !app.captureFenced }
            try #require(app.phase.isRolling, "\(app.error ?? "Never rolled")")
            app.selectWiFiCamera(nil)
            #expect(app.wifiCamera === source)
            for _ in 0..<20 {
                let frame = source.frame
                try await CaptureTestRig.until { source.frame !== frame }
            }
            if index == 1 { app.toggleRecord() } else { publisher.terminate() }
            try await CaptureTestRig.until { !app.captureFenced }
            let files = doc.meta.takes.filter { $0.number == index }
            try #require(files.count == (app.mode.hasScreen ? 2 : 1), "\(app.error ?? "Missing take")")
            if app.mode.hasScreen {
                let screen = try #require(files.first { $0.kind == .screen })
                let url = doc.url.appending(path: screen.file)
                #expect(try Data(contentsOf: url) == Data("screen".utf8))
                #expect(try Data(contentsOf: CursorLog.file(for: url)) == Data("cursor".utf8))
            }
            let take = try #require(files.first { $0.kind == .camera })
            #expect(take.kind == .camera && take.number == index)
            let asset = AVURLAsset(url: doc.url.appending(path: take.file))
            let videos = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try #require(videos.first)
            let pixels = try await video.load(.naturalSize)
            let transform = try await video.load(.preferredTransform)
            #expect(pixels == CGSize(width: 320, height: 180))
            let displayed = CGRect(origin: .zero, size: pixels).applying(transform).size
            #expect(displayed == (turn == .horizontal ? pixels : CGSize(width: 180, height: 320)))
            #expect(transform.b == (turn == .left ? -1 : turn == .right ? 1 : 0))
            #expect(audio.count == 1)
            #expect((take.duration ?? 0) > 0.4)
        }
        #expect(app.error != nil && !app.admitRecord())
        #expect(rig.devices.starts == 0)
        if app.mode.hasScreen {
            let retry = try WiFiCamera(endpoint: endpoint)
            app.selectWiFiCamera(retry)
            #expect(app.wifiCamera?.rotation == .right && !retry.automatic)
        }
        app.selectWiFiCamera(nil)
        #expect(app.wifiCamera == nil)
    }
}
