import AppKit
import SwiftUI
import Testing
@testable import Takes

/// The docked chat stays mounted when its slot goes out of sight, and the hidden copy skips
/// streamed words (2026-10-04: moving the chat between slots made each tab switch 2-3x slower).
@MainActor
enum SlotHarness {
    @Observable final class Slot { var active = true }

    struct Harness: View {
        let hub: ChatHub
        let target: ChatTarget
        let slot: Slot
        var body: some View {
            ChatSlot(hub: hub, target: target, active: slot.active) { Color.clear }
        }
    }

    /// A docked chat for `session` in a slot, in a window off every screen.
    static func host(_ slot: Slot, session: URL) -> (NSHostingView<AnyView>, NSWindow, ClaudeChat, AppModel) {
        let app = AppModel()
        app.chats.open = true
        app.chats.docked = true
        let chat = app.chats.chat(session)
        let target = ChatTarget(chat: chat, title: "Slot", session: session)
        let view = NSHostingView(rootView: AnyView(Harness(hub: app.chats, target: target, slot: slot)
            .environment(app).frame(width: 1200, height: 800)))
        view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1200, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        return (view, window, chat, app)
    }

    static func settle(_ view: NSView) {
        for _ in 0..<8 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); view.layoutSubtreeIfNeeded() }
    }

    /// Off every screen, animations never end: a chat sliding out would stay. So no animation.
    static func set(_ slot: Slot, _ active: Bool) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { slot.active = active }
    }

    static func scrollViews(_ v: NSView) -> Set<ObjectIdentifier> {
        var out: Set<ObjectIdentifier> = v is NSScrollView ? [ObjectIdentifier(v)] : []
        for s in v.subviews { out.formUnion(scrollViews(s)) }
        return out
    }
}

@MainActor
@Suite struct ChatSlotTests {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    @Test func theFirstEditingKeyStaysWithTheChatField() throws {
        let session = FileManager.default.temporaryDirectory.appending(path: "chat-key-\(UUID())")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: session) }
        let app = AppModel(library: Library(root: session))
        let chat = app.chats.chat(session)
        let target = ChatTarget(chat: chat, title: "First key", session: session)
        let other = NSTextField(string: "Another field")
        let host = NSHostingView(rootView: ChatPanel(hub: app.chats, chat: chat, target: target)
            .environment(app))
        let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: 600, height: 560),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 560))
        host.frame = CGRect(x: 0, y: 0, width: 390, height: 560)
        other.frame = CGRect(x: 400, y: 0, width: 140, height: 24)
        content.addSubview(host)
        content.addSubview(other)
        window.contentView = content
        defer { window.contentView = nil }
        SlotHarness.settle(host)

        let editableField = descendants(host).compactMap { $0 as? ChatEditor.Input }.first { $0.isEditable }
        let field = try #require(editableField)
        try #require(window.makeFirstResponder(other))
        #expect(!ChatFieldFocus.owns(window.firstResponder))
        try #require(window.makeFirstResponder(field))
        #expect(ChatFieldFocus.owns(window.firstResponder))
        app.commentMode = true
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                  charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: Key.escape))
        #expect(app.handleKey(escape, in: window) === escape)
        #expect(app.commentMode)
    }

    @Test func anOverflowingQueueScrollsSeparatelyFromTheTranscript() throws {
        let session = FileManager.default.temporaryDirectory.appending(path: "chat-queue-\(UUID())")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer {
            ClaudeChat.flushSaves()
            try? FileManager.default.removeItem(at: session)
        }
        let app = AppModel(library: Library(root: session))
        let chat = app.chats.chat(session)
        chat.queued = (1...30).map { "Queued message \($0)" }
        let target = ChatTarget(chat: chat, title: "Queue", session: session)
        let host = NSHostingView(rootView: ChatPanel(hub: app.chats, chat: chat, target: target)
            .environment(app))
        let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: 390, height: 560),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        SlotHarness.settle(host)

        let scrolls = descendants(host).compactMap { $0 as? NSScrollView }.filter { $0.frame.height > DS.Space.s32 }
        let queue = try #require(scrolls.first { ($0.documentView?.bounds.height ?? 0) > $0.documentVisibleRect.height * 2 })
        let transcript = try #require(scrolls.first { $0 !== queue })
        #expect(transcript.frame.height > queue.frame.height)
        let transcriptOffset = transcript.documentVisibleRect.origin
        let clip = queue.contentView
        let requested = CGRect(origin: CGPoint(x: 0, y: queue.documentView?.bounds.height ?? 0), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(requested).origin)
        queue.reflectScrolledClipView(clip)
        #expect(queue.documentVisibleRect.minY > 0)
        #expect(transcript.documentVisibleRect.origin == transcriptOffset)
        let hasField = descendants(host).compactMap { $0 as? ChatEditor.Input }.contains { $0.isEditable }
        #expect(hasField)
    }

    @Test func switchingTheSlotKeepsTheChat() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "chatslot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = dir.appending(path: "P/2026-10-04-slot")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let slot = SlotHarness.Slot()
        let (view, window, _, _) = SlotHarness.host(slot, session: session)
        defer { window.orderOut(nil) }
        SlotHarness.settle(view)
        // The hidden slot drops its composer, including the editor's own six-line viewport.
        func transcriptScrolls() -> Set<ObjectIdentifier> {
            Set(descendants(view).compactMap { $0 as? NSScrollView }
                .filter { !($0.documentView is ChatEditor.Input) }.map(ObjectIdentifier.init))
        }
        let before = transcriptScrolls()
        #expect(!before.isEmpty)
        SlotHarness.set(slot, false)
        SlotHarness.settle(view)
        #expect(transcriptScrolls() == before)
        SlotHarness.set(slot, true)
        SlotHarness.settle(view)
        #expect(transcriptScrolls() == before)
    }
}

// In ChatRunTests: it sets the one fake claude, so it must not run beside those tests.
extension ChatRunTests {
    @Test func theHiddenDockedChatSkipsStreamedWords() async throws {
        defer { cleanup() }
        // Each word waits for the test (a word-<run>-<i> file), so every word is a change the view sees on
        // its own, however busy the Mac. A fixed 25 ms per word let a slow Mac fold many into one.
        let words = 20
        try fake(#"""
        echo '{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}'
        for i in $(seq 1 \#(words)); do
          while [ -d "\#(dir.path)" ] && [ ! -e "\#(dir.path)/word-$n-$i" ]; do sleep 0.01; done
          echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"word '$i' "}}}'
        done
        """#)
        let slot = SlotHarness.Slot()
        let (view, window, chat, _) = SlotHarness.host(slot, session: session)
        defer { window.orderOut(nil) }

        func stream(_ run: Int) async -> Int {
            SlotHarness.settle(view)
            let start = Perf.count("ChatRows")
            chat.send("Go", title: "Slot", onStage: nil)
            for i in 1...words {
                FileManager.default.createFile(atPath: dir.appending(path: "word-\(run)-\(i)").path, contents: nil)
                await until { chat.messages.last?.text.contains("word \(i) ") == true }
                view.layoutSubtreeIfNeeded()  // the shown copy draws this word before the next comes
            }
            await until { !chat.running }
            SlotHarness.settle(view)
            return Perf.count("ChatRows") - start
        }

        SlotHarness.set(slot, false)
        let hidden = await stream(1)
        SlotHarness.set(slot, true)
        let shown = await stream(2)
        print("hidden copy drew \(hidden) times, shown \(shown), for \(words) words")
        #expect(chat.messages.last?.text.contains("word \(words) ") == true)
        // Hidden: only when the run starts and ends (3). Shown: for each word too (21). Without the
        // freeze, both were about one per word. The count is for the whole test run, so other tests add a little.
        #expect(hidden < words / 2, "hidden copy redrew \(hidden) times for \(words) words")
        #expect(shown >= words / 2, "shown copy redrew \(shown) times for \(words) words")
    }
}
