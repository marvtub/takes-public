import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Takes

// The welcome pages as a new user sees them (2026-10-06): the window on an empty library, the
// modal on top. TAKES_ONBOARDING=/tmp/shots ./test.sh --filter OnboardingShots
let onboardingDir = ProcessInfo.processInfo.environment["TAKES_ONBOARDING"]

@MainActor @Suite(.serialized) struct OnboardingShots {
    let size = CGSize(width: 1360, height: 860)

    func shoot(_ name: String, _ view: some View, dark: Bool, size: CGSize? = nil, directory: URL? = nil) async {
        let size = size ?? self.size
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        let end = Date().addingTimeInterval(1.5)
        while Date() < end { try? await Task.sleep(for: .milliseconds(100)); host.layoutSubtreeIfNeeded() }
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        try? rep.representation(using: .png, properties: [:])?
            .write(to: (directory ?? URL(fileURLWithPath: onboardingDir!)).appending(path: "\(name).png"))
    }

    /// The motion: every page filmed for a few seconds at 20 frames a second, as numbered PNGs in
    /// <dir>/motion-<page>/. ffmpeg turns them into a clip.
    @Test(.enabled(if: onboardingDir != nil && ProcessInfo.processInfo.environment["TAKES_MOTION"] != nil))
    func motion() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")
        for f in (try? FileManager.default.contentsOfDirectory(at: repo.appending(path: "assets/fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        NSApp.applicationIconImage = NSImage(contentsOf: repo.appending(path: "assets/Takes.icns"))
        Onboarding.shared.media = repo.appending(path: "assets/onboarding")
        Onboarding.shared.mascot = NSImage(contentsOf: repo.appending(path: "assets/brand/mascot-512.png"))
        Look.shared.reset()
        defer { Look.shared.reset() }
        let setup = Setup.shared
        setup.agent = .ok; setup.signedIn = .ok; setup.ffmpeg = .ok; setup.devTools = .ok
        let app = AppModel()
        let flow = Onboarding.shared
        let card = CGSize(width: 960, height: 600)
        let slow = 6.0
        Onboarding.pace = slow
        defer { Onboarding.pace = 1 }
        for p in 0..<Onboarding.pages {
            flow.page = p
            let dir = URL(fileURLWithPath: onboardingDir!).appending(path: "motion-\(p + 1)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let view = OnboardingCard(flow: flow).environment(app).tint(Theme.accent).font(Theme.body)
                .foregroundStyle(Theme.ink).frame(width: card.width, height: card.height).background(Theme.canvas)
            let host = NSHostingView(rootView: AnyView(view))
            host.frame = NSRect(origin: .zero, size: card)
            let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: card.width, height: card.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.orderFrontRegardless()
            // A frame takes ~130 ms to draw here, so the motion runs `slow` times slower and each frame
            // keeps its time in the app: ffmpeg plays them at real speed (times.txt, concat form).
            let start = Date()
            var times = "ffconcat version 1.0\n"
            var last: (String, Double)?
            var i = 0
            while Date().timeIntervalSince(start) < (p == 1 ? 9 : 5) * slow {
                try? await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: rep)
                let name = String(format: "%04d.jpg", i)
                try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])?.write(to: dir.appending(path: name))
                let t = Date().timeIntervalSince(start) / slow
                if let last { times += "file \(last.0)\nduration \(String(format: "%.3f", t - last.1))\n" }
                last = (name, t)
                i += 1
            }
            if let last { times += "file \(last.0)\nduration 0.1\n" }
            try times.write(to: dir.appending(path: "times.txt"), atomically: true, encoding: .utf8)
            window.orderOut(nil)
        }
    }

    /// Check the real hit targets as well as the pictures: the switches below the video
    /// must receive clicks even though they extend beyond the video frame.
    @Test(.enabled(if: onboardingDir != nil)) func trySample() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")
        let flow = Onboarding()
        flow.media = repo.appending(path: "assets/onboarding")
        flow.mascot = NSImage(contentsOf: repo.appending(path: "assets/brand/mascot-512.png"))
        flow.show()
        let app = AppModel()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        app.library.setRoot(root)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 910, height: 532),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: JustAsk(flow: flow).environment(app))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        func player(in v: NSView) -> AVPlayer? {
            if let p = (v.layer as? AVPlayerLayer)?.player { return p }
            for child in v.subviews { if let p = player(in: child) { return p } }
            return nil
        }
        func click(_ x: CGFloat, _ y: CGFloat) throws {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0))
                window.sendEvent(event)
            }
        }
        try await CaptureTestRig.until { (player(in: host)?.currentTime().seconds ?? 0) > 0.6 }
        let original = try #require(player(in: host))
        #expect(original.isMuted)
        try click(645, 155)
        try await CaptureTestRig.until { flow.sample == .captions && player(in: host) !== original }
        try await CaptureTestRig.until { (player(in: host)?.currentTime().seconds ?? 0) > 0.4 }
        #expect(original.rate == 0)
        try click(302, 43)
        try await CaptureTestRig.until { flow.sample == .map && (player(in: host)?.currentTime().seconds ?? 0) >= 6 }
        try click(165, 43)
        try await CaptureTestRig.until { flow.sample == .original }
        #expect(flow.shown && app.library.projects.isEmpty && app.library.current == nil)
    }

    @Test(.enabled(if: onboardingDir != nil)) func pages() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")
        for f in (try? FileManager.default.contentsOfDirectory(at: repo.appending(path: "assets/fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        NSApp.applicationIconImage = NSImage(contentsOf: repo.appending(path: "assets/Takes.icns"))
        Onboarding.shared.media = repo.appending(path: "assets/onboarding")
        Onboarding.shared.mascot = NSImage(contentsOf: repo.appending(path: "assets/brand/mascot-512.png"))
        Onboarding.tiles = repo.appending(path: "assets/onboarding/styles")
        Look.shared.reset()
        Onboarding.pace = 0  // Capture the settled card even when the offscreen window draws slowly.
        defer { Look.shared.reset(); Onboarding.pace = 1 }
        let d = UserDefaults.standard
        d.set(false, forKey: "chatOpen")

        let empty = FileManager.default.temporaryDirectory.appending(path: "takes-onboarding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let app = AppModel()
        app.library.setRoot(empty)
        let flow = Onboarding.shared
        flow.shown = true
        func window() -> some View {
            ContentView(library: app.library).environment(app).tint(Theme.accent).font(Theme.body).foregroundStyle(Theme.ink)
                .overlay { OnboardingLayer().environment(app) }
        }
        let setup = Setup.shared
        let quick = ProcessInfo.processInfo.environment["TAKES_JUST_ASK_ONLY"] != nil
        for dark in [true, false] {
            let tag = dark ? "" : "-light"
            for p in 0..<Onboarding.pages {
                flow.page = p
                if p == 0 {
                    flow.show()
                    await shoot("1-welcome\(tag)", window(), dark: dark)
                    flow.sample = .captions
                    await shoot("1-result\(tag)", window(), dark: dark)
                    flow.sample = nil
                    if quick { break }
                } else if p == 2 {
                    // A new Mac: nothing installed yet.
                    flow.hasIdea = true; flow.idea = "How I plan my week"
                    setup.agent = .missing; setup.signedIn = .missing; setup.ffmpeg = .missing; setup.devTools = .missing
                    await shoot("3-start-setup\(tag)", window(), dark: dark)
                    setup.agent = .ok; setup.signedIn = .ok; setup.ffmpeg = .ok; setup.devTools = .ok; setup.devTools = .ok
                    await shoot("3-start-ready\(tag)", window(), dark: dark)
                    flow.hasIdea = false; flow.idea = ""
                    await shoot("3-suggest\(tag)", window(), dark: dark)
                    flow.hasIdea = true
                } else if p == 3 {
                    flow.ownStage = false; flow.look = "Magazine"
                    await shoot("4-look\(tag)", window(), dark: dark)
                    flow.ownStage = true; flow.look = nil
                    await shoot("4-own\(tag)", window(), dark: dark)
                    flow.ownStage = false; flow.look = "Magazine"
                } else {
                    await shoot("2-idea\(tag)", window(), dark: dark)
                }
            }
        }
        flow.shown = false
        if quick { return }

        // What "Write my script" leads to: a new session on Record, the chat open, the script in
        // place. A fake claude writes the script, as the real one does through its tools.
        let fake = empty.appending(path: "claude")
        try #"""
        #!/bin/bash
        cat > /dev/null
        d=$(ls -d "\#(empty.path)"/Inbox/*/ | head -1)
        printf '%s\n' "Most weeks plan themselves. Mine don't." "" "Every Sunday I take ten minutes and pick three things." "Not ten. Three." "" "If the week goes wrong, those three still get done." "Everything else is a bonus." "" "Try it this Sunday." > "${d}script.md"
        echo '{"type":"system","subtype":"init"}'
        echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Write","input":{"file_path":"'"${d}"'script.md"}}]}}'
        echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}'
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Your script is in the session: about 30 seconds, three short parts. Press record when you are ready, or ask me to change a line."}]}}'
        echo '{"type":"result","subtype":"success","result":"","modelUsage":{}}'
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        ClaudeChat.claudeOverride = fake.path
        defer { ClaudeChat.claudeOverride = nil }
        flow.write("How I plan my week", app: app)
        flow.done(app: app)
        let doc = try #require(app.library.current)
        let chat = app.chats.chat(doc.url)
        let end = Date().addingTimeInterval(10)
        while chat.running && Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        app.library.reload()
        for dark in [true, false] {
            await shoot("5-after-write\(dark ? "" : "-light")", window(), dark: dark)
        }
    }
}
