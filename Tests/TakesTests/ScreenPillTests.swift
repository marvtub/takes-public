import AppKit
import CoreText
import SwiftUI
import Testing
@testable import Takes

@MainActor
struct ScreenPillTests {
    @Test func modesSayWhatTheyRecord() {
        #expect(Mode.camera.hasCamera && !Mode.camera.hasScreen)
        #expect(Mode.cameraScreen.hasCamera && Mode.cameraScreen.hasScreen)
        #expect(!Mode.screen.hasCamera && Mode.screen.hasScreen)
        // A saved mode from before the pill still reads.
        #expect(Mode(rawValue: "Camera + Screen") == .cameraScreen)
    }

    @Test func chooseOnceForTwoScreensAndNeverSubstituteAnotherSource() throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let screen = rig.app.screen
        let mac = ScreenRecorder.Display(id: 1, name: "Built-in", key: "laptop")
        let right = ScreenRecorder.Display(id: 2, name: "Studio", key: "external")
        screen.displays = [mac, right]
        screen.prepareSelection()
        rig.app.mode = .cameraScreen
        #expect(!screen.canRecord && !rig.app.admitRecord())
        screen.choose(right)
        #expect(screen.sourceLabel == "Studio" && screen.canRecord)
        screen.displays = [mac]
        #expect(!screen.canRecord && !rig.app.admitRecord())
        screen.prepareSelection()
        #expect(!screen.canRecord)
        screen.displays = [.init(id: 77, name: "Studio", key: "external"), mac]
        screen.prepareSelection()
        #expect(screen.display?.id == 77)
        let window = ScreenRecorder.Window(id: 4, app: "Notes", title: "Script", pid: 22)
        screen.windows = [window]
        screen.choose(window)
        #expect(screen.canRecord && screen.display == nil)
        screen.windows = [.init(id: 4, app: "Mail", title: "Inbox", pid: 33)]
        #expect(!screen.canRecord && screen.display == nil && !rig.app.admitRecord())
        screen.choose(mac)
        #expect(screen.canRecord && screen.window == nil && screen.display == mac)
        screen.selectionLocked = true
        screen.choose(right)
        screen.choose(window)
        #expect(screen.display == mac)
    }

    @Test func bubbleFollowsTheChosenScreenUnlessDragged() {
        let left = CGRect(x: -1600, y: 180, width: 1600, height: 900)
        let old = CGPoint(x: 44, y: 20)
        let custom = CGPoint(x: -800, y: 280)
        #expect(ScreenPill.bubbleOrigin(in: left, saved: old, dragged: false) == left.origin)
        #expect(ScreenPill.bubbleOrigin(in: left, saved: custom, dragged: false) == custom)
        #expect(ScreenPill.bubbleOrigin(in: left, saved: old, dragged: true) == nil)
    }

    @Test func windowFollowsTheDisplayContainingMostOfIt() {
        let screens: [(CGDirectDisplayID, CGRect)] = [(1, CGRect(x: 0, y: 0, width: 1728, height: 1117)),
                                                      (2, CGRect(x: 1728, y: -323, width: 2560, height: 1440))]
        #expect(ScreenPill.displayForWindow(CGRect(x: 1200, y: 0, width: 700, height: 800), screens: screens) == 1)
        #expect(ScreenPill.displayForWindow(CGRect(x: 1600, y: -200, width: 700, height: 800), screens: screens) == 2)
        #expect(ScreenPill.displayForWindow(CGRect(x: -800, y: 0, width: 700, height: 800), screens: screens) == nil)
    }

    @Test func aPlaceOffEveryScreenIsForgotten() {
        let key = "pillOriginTest"
        UserDefaults.standard.set([-99999.0, -99999.0], forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        #expect(ScreenPill.origin(key) == nil)
    }

    /// The pill idle, with the notch open, and recording with and without the notch.
    /// Off by default: `TAKES_SNAPSHOT=/some/dir ./test.sh --filter ScreenPill`.
    @Test func sheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets")
        for f in (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        let mode = app.mode
        app.screen.displays = [.init(id: 1, name: "Built-in", key: "laptop"), .init(id: 2, name: "VG27AQL5A", key: "external")]
        app.screen.prepareSelection()
        defer { app.mode = mode }
        let states: [(String, Mode, Bool, Phase)] = [
            ("pick", .cameraScreen, false, .idle),
            ("idle-both", .cameraScreen, false, .idle),
            ("idle-screen-notch", .screen, true, .idle),
            ("countdown", .cameraScreen, false, .countdown(2)),
            ("recording", .cameraScreen, false, .recording(Date().addingTimeInterval(-42))),
            ("recording-notch", .cameraScreen, true, .recording(Date().addingTimeInterval(-42))),
            ("idle-keys", .screen, false, .idle),
            ("recording-keys", .screen, false, .recording(Date().addingTimeInterval(-42))),
        ]
        let keys = KeyLog.on
        defer { KeyLog.on = keys; app.screen.keysLive = false }
        for (name, m, notch, phase) in states {
            // 2026-10-30: the pill's ⌨, on before Record and lit while the take notes shortcuts.
            if name == "idle-both" { app.screen.choose(app.screen.displays[1]) }
            KeyLog.on = name.hasSuffix("-keys")
            app.screen.keysLive = name == "recording-keys"
            app.mode = m
            app.notchOpen = notch
            app.phase = phase
            let v = ScreenPillView().environment(app).environment(\.colorScheme, .dark)
                .background(Color(red: 0.16, green: 0.17, blue: 0.19))
            let out = URL(fileURLWithPath: dir).appending(path: "pill-\(name).png")
            // ImageRenderer draws no AppKit views (the camera and mic menus), and a window capture
            // draws thin lines at a rounded shape's sides: idle needs the window, the rest do not.
            if phase == .idle {
                let host = NSHostingView(rootView: v)
                let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: ScreenPill.size.width, height: ScreenPill.size.height),
                                   styleMask: .borderless, backing: .buffered, defer: false)
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: out)
            } else {
                let r = ImageRenderer(content: v)
                r.scale = 2
                let img = try #require(r.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                try #require(img.representation(using: .png, properties: [:])).write(to: out)
            }
        }
        app.phase = .idle
        app.notchOpen = false
    }
}
