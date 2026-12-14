import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Takes

/// The start panel as PNGs, light and dark, with and without a last session. Only with START_SHOTS_OUT (a folder).
@MainActor @Suite struct StartPanelTests {
    @Test func launchKeepsTheProjectWithoutOpeningItsFirstSession() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = Library(root: root)
        let doc = try #require(original.createSession())
        let lib = Library(root: root, startAtHome: true)
        lib.reload()
        #expect(lib.selectedProject?.resolvingSymlinksInPath().path == doc.url.deletingLastPathComponent().resolvingSymlinksInPath().path)
        #expect(lib.current == nil && lib.selectedSessions.isEmpty)
        #expect(lib.sessions.count == 1)
        #expect(SessionView.latest(lib.sessions) == nil)
    }

    @Test func continueUsesTheLastVisitedRealDraftAndItsVideoTime() throws {
        let key = UUID().uuidString
        let d = try #require(UserDefaults(suiteName: key))
        let root = FileManager.default.temporaryDirectory.appending(path: key)
        defer { d.removePersistentDomain(forName: key); try? FileManager.default.removeItem(at: root) }
        let lib = Library(root: root, startAtHome: true)
        let doc = try #require(lib.createSession())
        let edits = doc.url.appending(path: "edits")
        try FileManager.default.createDirectory(at: edits, withIntermediateDirectories: true)
        let video = edits.appending(path: "cut.mp4")
        try Data().write(to: video)
        let another = try #require(lib.createSession())
        try "Another draft".write(to: another.url.appending(path: "script.md"), atomically: true, encoding: .utf8)
        let empty = try #require(lib.createSession())
        SessionView.write(doc.url, mode: .record, file: video, time: 3.42, defaults: d)
        SessionView.write(empty.url, mode: .record, file: nil, time: nil, defaults: d)
        let last = try #require(SessionView.latest(lib.sessions, defaults: d))
        #expect(last.session.url == doc.url && last.video?.path == video.path && last.time == 3.42)
        var archived = last.session
        archived.archived = true
        #expect(SessionView.latest([archived], defaults: d) == nil)
        try FileManager.default.removeItem(at: video)
        let fallback = try #require(SessionView.latest(lib.sessions, defaults: d))
        #expect(fallback.session.url == another.url && fallback.video == nil && fallback.time == nil)
    }

    @Test func homeWorkspaceShots() async throws {
        guard let snapDir else { return }
        revealAtOnce = true
        defer { revealAtOnce = false }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets")
        let previous = Onboarding.shared.mascot
        Onboarding.shared.mascot = NSImage(contentsOf: assets.appending(path: "brand/mascot-512.png"))
        defer { Onboarding.shared.mascot = previous }
        let lib = Library(root: root, startAtHome: true)
        lib.createProject("My videos")
        let doc = try #require(lib.createSession())
        doc.script = "See those houses? That’s Longyearbyen, here in Svalbard."
        lib.renameSession(doc, to: "Svalbard, Norway")
        let edits = doc.url.appending(path: "edits")
        try FileManager.default.createDirectory(at: edits, withIntermediateDirectories: true)
        let cut = edits.appending(path: "Rough cut.mp4")
        try FileManager.default.copyItem(at: assets.appending(path: "onboarding/svalbard-edit.mp4"), to: cut)
        let take = Take(number: 1, kind: .camera, file: "take-01-camera.mp4", startedAt: .now, duration: 6)
        try FileManager.default.copyItem(at: assets.appending(path: "onboarding/svalbard.mp4"), to: doc.fileURL(take))
        doc.addTakes([take], prepare: false)
        doc.close()
        SessionView.write(doc.url, mode: .record, file: cut, time: 3.4)
        for tag in ["light", "dark", "resumed"] {
            // One window per launch. Offscreen snapshot windows can outlive their screenshot.
            let app = AppModel(library: Library(root: root, startAtHome: true))
            let screen = ContentView(library: app.library).environment(app).font(Theme.body).foregroundStyle(Theme.ink)
            let draft = try #require(SessionView.latest(app.library.sessions))
            #expect(draft.time == 3.4)
            let resume = Task { @MainActor in
                guard tag == "resumed" else { return }
                app.continueEditing(draft)
                #expect(app.resumedEdit?.path == cut.path)
                #expect(app.pendingSeek == 3.4)
                let deadline = Date().addingTimeInterval(10)
                while Date() < deadline {
                    if let p = app.player, abs(p.currentTime().seconds - 3.4) < 0.02 { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let player = try #require(app.player)
                let time = player.currentTime().seconds
                #expect(abs(time - 3.4) < 0.02, "Saved frame: \(time), duration: \(player.currentItem?.duration.seconds ?? -1), pending: \(app.pendingSeek ?? -1)")
                #expect(player.rate == 0)
            }
            await ReadmeShots().shoot("home-\(tag)", screen, dark: tag == "dark", wait: tag == "resumed" ? 6 : 3,
                                      size: CGSize(width: tag == "dark" ? 1000 : 1350, height: 720), tab: .record, dir: snapDir, usePlayhead: true)
            try await resume.value
        }
    }

    @Test func shots() async throws {
        guard let out = ProcessInfo.processInfo.environment["START_SHOTS_OUT"] else { return }
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets")
        for f in (try? FileManager.default.contentsOfDirectory(at: assets.appending(path: "fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        for (name, last) in [("last", "WebMCP in two apps" as String?), ("first", nil)] {
            for dark in [false, true] {
                let image = NSImage(contentsOf: assets.appending(path: "brand/mascot-512.png"))
                let clip = assets.appending(path: "onboarding/svalbard-edit.mp4")
                let panel = StartPanel(last: last, video: last == nil ? nil : clip, time: last == nil ? nil : 3.4,
                                       mascot: Mascot(size: 96, artwork: image))
                let host = NSHostingView(rootView: panel.environment(\.colorScheme, dark ? .dark : .light))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = NSRect(x: 0, y: 0, width: 460, height: 720)
                let win = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: host.frame.size),
                                   styleMask: .borderless, backing: .buffered, defer: false)
                win.isReleasedWhenClosed = false
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(300))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: out).appending(path: "start-\(name)-\(dark ? "dark" : "light").png"))
                win.contentView = nil
            }
        }
    }
}
