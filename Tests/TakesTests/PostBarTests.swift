import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Takes

/// The post's bar is quiet (2026-12-19): the platform switch on the left, history and copy on the right.
/// The "Main" tab and the length come only when they help.
@Suite struct PostBarTests {
    @Test func aPostWithNoVariantHasNoMainTab() {
        let ids = PlatformPostPane.sectionIDs(content: true, slides: false, variants: false, counter: false)
        #expect(ids.bar == ["post.switch"])
        #expect(ids.tools == ["post.actions"])
        #expect(ids.main == ["post.feed"] && ids.side == ["post.side"])
        // A variant brings the tabs back; slides keep their switch.
        #expect(PlatformPostPane.sectionIDs(content: true, slides: true, variants: true, counter: false).bar
                == ["post.switch", "post.variants", "post.slides"])
        #expect(PlatformPostPane.sectionIDs(content: true, slides: false, variants: false, counter: true).tools
                == ["post.counter", "post.actions"])
        // No post yet: only the switch.
        #expect(PlatformPostPane.sectionIDs(content: false, slides: true, variants: true, counter: true).bar == ["post.switch"])
    }

    @Test func theLengthShowsOnlyWhenItHelps() {
        // LinkedIn has its count under the text while you edit: the bar warns only about a post that is too long.
        #expect(!PlatformPostPane.showsCounter(.linkedin, editing: false, over: false))
        #expect(!PlatformPostPane.showsCounter(.linkedin, editing: true, over: false))
        #expect(PlatformPostPane.showsCounter(.linkedin, editing: false, over: true))
        for p in [PostPlatform.x, .youtube, .vertical] {
            #expect(!PlatformPostPane.showsCounter(p, editing: false, over: false))
            #expect(PlatformPostPane.showsCounter(p, editing: true, over: false))
            #expect(PlatformPostPane.showsCounter(p, editing: false, over: true))
        }
        // The article is always in its editor.
        #expect(PlatformPostPane.showsCounter(.article, editing: false, over: false))
    }

    /// Off by default: `TAKES_SNAPSHOT=/some/dir ./test.sh --filter PostBarTests`. The card while you edit (the count
    /// is under the text) and the "Cover" label as it shows on the video.
    @MainActor @Test func snapshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets")
        for f in (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        let s = FileManager.default.temporaryDirectory.appending(path: "postbar-\(UUID().uuidString)/P/2026-12-19-a")
        try FileManager.default.createDirectory(at: s.appending(path: "edits"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: s.deletingLastPathComponent().deletingLastPathComponent()) }
        let video = s.appending(path: "edits/a-v1.mp4")
        FileManager.default.createFile(atPath: video.path, contents: Data("x".utf8))
        let text = "I use one boring tool every single day.\nIt is not an AI model.\n\nIt is a text file called notes.\nEvery agent I run reads it first."
        let v = VStack(spacing: 20) {
            LinkedInCard(text: .constant(text), media: nil, expanded: .constant(true), highlights: [], reveal: nil, focusToken: 0,
                         onSelect: { _ in }, onComment: {}, onExpand: {})
                .frame(width: 560)
            ZStack(alignment: .topTrailing) {
                Color.black.frame(width: 560, height: 120)
                CoverPicker(session: s, platform: .linkedin, video: video, pill: true, shown: true).padding(10)
            }
        }
        .padding(24).background(Theme.canvas).environment(AppModel())
        let host = NSHostingView(rootView: v)
        host.appearance = NSAppearance(named: .aqua)
        let size = host.fittingSize
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = host
        win.orderFrontRegardless()
        for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        win.orderOut(nil)
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appending(path: "post-card-editing.png"))
    }
}
