import AppKit
import SwiftUI
import Testing
@testable import Takes

@MainActor
final class FieldWidthBox: ObservableObject {
    @Published var width: CGFloat = 300
    var events: [String] = []
}

private struct FieldHost: View {
    @ObservedObject var box: FieldWidthBox
    @State private var draft = ""
    @State private var focused = false
    @StateObject private var dictation = Dictation()

    var body: some View {
        VStack {
            Spacer()
            ChatField(draft: $draft, focused: $focused, dictation: dictation,
                      placeholder: "Message Takes", running: true, canSend: true,
                      send: { box.events.append(draft) }, stop: { box.events.append("stop") },
                      steer: { box.events.append("steer") })
                .frame(width: box.width)
        }
        .padding(12)
        .frame(width: 640, height: 260, alignment: .bottomLeading)
        .background(Theme.paper)
        .onAppear { focused = true }
    }
}

@MainActor
@Suite struct ChatFieldTests {
    @Test func cancellingPermissionPreventsALateMicStart() async {
        let mic = Dictation()
        var requests = 0
        await mic.start(into: .constant("")) {
            requests += 1
            #expect(mic.starting)
            await mic.start(into: .constant("")) { requests += 1; return false }
            mic.cancel()
            return false
        }
        #expect(requests == 1)
        #expect(!mic.starting && !mic.active && mic.problem == nil)
    }

    /// The box got wider while you typed: the words must wrap at the new width, not the old one
    /// (2026-10-09: they broke at half the box and the top line was cut off). TAKES_SNAPSHOT: pictures.
    @Test func wordsWrapAtTheBoxsWidth() async throws {
        let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"]
        let box = FieldWidthBox()
        let host = NSHostingView(rootView: FieldHost(box: box))
        host.appearance = NSAppearance(named: .darkAqua)
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 640, height: 260),
                            styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = host
        defer { win.contentView = nil }
        func spin(_ s: Double = 0.6) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func shot(_ name: String) throws {
            spin()
            let ed = try #require(win.firstResponder as? NSTextView)
            let area = try #require(ed.textContainer)
            #expect(abs(area.size.width - ed.bounds.width) < 1, "\(name): wraps at \(area.size.width), box \(ed.bounds.width)")
            guard let dir else { return }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appending(path: name + ".png"))
        }
        let deadline = Date().addingTimeInterval(10)
        while !(win.firstResponder is ChatEditor.Input), Date() < deadline {
            ChatBench.frame(host)
            await Task.yield()
        }
        let ed = try #require(win.firstResponder as? ChatEditor.Input, "no editor")
        ed.insertText("Add some hook variations to each of the three posts please", replacementRange: ed.selectedRange())
        try shot("1-narrow")
        box.width = 600
        try shot("2-wide")
        for line in ["second line", "third line", "fourth line", "fifth line"] {
            ed.insertNewlineIgnoringFieldEditor(nil)
            ed.insertText(line, replacementRange: ed.selectedRange())
            spin(0.2)
        }
        try shot("3-lines")
        box.width = 300
        try shot("4-narrow-again")
        let text = ed.string
        let keys: [(UInt16, NSEvent.ModifierFlags)] = [(36, []), (36, .command), (Key.escape, [])]
        for (code, flags) in keys {
            let chars = code == Key.escape ? "\u{1b}" : "\r"
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code))
            ed.keyDown(with: event)
        }
        #expect(box.events == [text, "steer", "stop"])
    }
}

@MainActor
@Suite(.serialized) struct ChatNativeOwnerTests {
    @Observable final class Layout {
        var hidden: Set<String> = []
        var hook = false
    }

    @Test(arguments: [true, false])
    func layoutKeepsEditorAndScrollOwners(docked: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "chat-owner-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = AppModel(library: Library(root: dir))
        let chat = app.chats.chat(dir)
        let target = ChatTarget(chat: chat, title: "Draft", session: dir)
        let layout = Layout()
        let hook: BoardSectionsHook = { _, ids, source, _, native in
            AnyView(ForEach(ids, id: \.self) { id in
                if source.placement == nil && !layout.hidden.contains(id) { native(id) }
            })
        }
        let panel = ChatPanel(hub: app.chats, chat: chat, target: target, docked: docked)
                .environment(app)
                .environment(\.boardLayouts, BoardLayouts { _ in BoardLayoutOverride(hidden: layout.hidden) })
                .transaction { $0.disablesAnimations = true }
                .frame(width: 500, height: 620)
        // Keep the dynamic hook below the hosting root for real SwiftUI updates.
        let host = NSHostingView(rootView: OwnerHost(panel: panel, hook: hook, layout: layout))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 620),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            window.contentView = nil
            ClaudeChat.flushSaves()
        }
        // Set focus in this window without making it key alongside other AppKit tests.
        host.layoutSubtreeIfNeeded()
        let field = try #require(editableField(in: host))
        try #require(window.makeFirstResponder(field))
        let editor = field
        try #require(window.firstResponder === editor)
        let scroll = SlotHarness.scrollViews(host)
        try #require(!scroll.isEmpty)
        let draft = "Keep these words"
        let selection = NSRange(location: 5, length: 5)
        editor.insertText(draft, replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        editor.setSelectedRange(selection)
        SlotHarness.settle(host)
        try #require(editor.undoManager?.canUndo == true)
        try #require(editor.selectedRange() == selection)
        try #require(chat.draft == draft)

        layout.hook = true
        layout.hidden = ["chat.header", "chat.transcript", "chat.composer"]
        SlotHarness.settle(host)
        #expect(editableField(in: host) === field)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange() == selection)
        #expect(editor.undoManager?.canUndo == true)
        #expect(chat.draft == draft)
        #expect(SlotHarness.scrollViews(host).isSuperset(of: scroll))

        editor.setMarkedText("入力", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        let marked = editor.markedRange()
        #expect(editor.hasMarkedText())
        layout.hidden = []
        layout.hook = false
        SlotHarness.settle(host)
        #expect(editableField(in: host) === field)
        #expect(window.firstResponder === editor)
        #expect(editor.hasMarkedText())
        #expect(editor.markedRange() == marked)
        #expect(SlotHarness.scrollViews(host).isSuperset(of: scroll))
    }

    private func editableField(in view: NSView) -> ChatEditor.Input? {
        if let field = view as? ChatEditor.Input, field.isEditable { return field }
        return view.subviews.lazy.compactMap { editableField(in: $0) }.first
    }

    private struct OwnerHost<Panel: View>: View {
        let panel: Panel
        let hook: BoardSectionsHook
        let layout: Layout

        var body: some View {
            panel.environment(\.boardSectionsOverride, layout.hook ? hook : nil)
        }
    }
}
