import AppKit
import SwiftUI
import Testing
@testable import Takes

/// Type into the real editor, not just its Swift binding. The window stays offscreen and never becomes key.
@MainActor @Suite(.serialized) struct ChatInputBench {
    private func field(in view: NSView) -> NSView? {
        if (view as? NSTextView)?.isEditable == true || (view as? NSTextField)?.isEditable == true { return view }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }

    @Test(arguments: [true, false]) func longDraftKeepsOneScrollingEditor(home: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { ClaudeChat.flushSaves(); try? FileManager.default.removeItem(at: root) }
        let app = AppModel(library: Library(root: root, startAtHome: true))
        let chat = app.chats.chat(root)
        let flow = StartFlow()
        flow.chat = chat
        let target = ChatTarget(chat: chat, title: "Typing", session: root)
        let width: CGFloat = home ? 900 : 410
        let view = home ? AnyView(StartPanel(video: nil, flow: flow))
            : AnyView(ChatPanel(hub: app.chats, chat: chat, target: target, docked: true))
        let host = NSHostingView(rootView: view.environment(app).frame(width: width, height: 720))
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: width, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        SlotHarness.settle(host)
        let input = try #require(field(in: host))
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        let sample = String(repeating: "a few words ", count: 1300)
        let bench = ProcessInfo.processInfo.environment["TAKES_BENCH"] == "1"
        for length in bench ? [40, 3000, 15600] : [15600] {
            let initial = String(sample.prefix(length))
            if home { flow.draft = initial } else { chat.draft = initial }
            SlotHarness.settle(host)
            try #require(editor.string == initial)
            var times: [Double] = [], edits: [Double] = []
            let count = bench ? 33 : 1
            for i in 0..<count {
                var edit = 0.0
                let ms = ChatBench.ms {
                    edit = ChatBench.ms { editor.insertText("a", replacementRange: NSRange(location: length + i, length: 0)) }
                    ChatBench.frame(host)
                }
                if i >= 3 { times.append(ms); edits.append(edit) }
            }
            if bench {
                print("BENCH \(home ? "Home" : "Session") editor \(length): \(ChatBench.stats(times)); insert only \(ChatBench.stats(edits)); size \(editor.bounds.size)")
            }
            #expect(window.firstResponder === editor)
            #expect((home ? flow.draft : chat.draft) == initial + String(repeating: "a", count: count))
            #expect(editor.selectedRange().location == length + count)
        }
        // A growing field editor lays out the whole script on every key. Keep a bounded viewport instead.
        #expect(!editor.isFieldEditor)
        let scroll = try #require(editor.enclosingScrollView)
        #expect(scroll.contentSize.height <= 150)
        #expect(editor.bounds.height > scroll.contentSize.height)
        editor.setSelectedRange(NSRange(location: 1, length: 3))
        editor.insertText("🎬", replacementRange: editor.selectedRange())
        ChatBench.frame(host)
        #expect(editor.string.hasPrefix("a🎬w"))
        #expect(editor.selectedRange().location == 3)
    }
}
