import AppKit
import SwiftUI
import Testing
@testable import Takes

extension ChatInputBench {
    /// Same generated conversation and offscreen host as the December 21 audit.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_BENCH"] == "1"))
    func homeHistoryMount() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { ClaudeChat.flushSaves(); try? FileManager.default.removeItem(at: root) }
        let app = AppModel(library: Library(root: root, startAtHome: true))
        for n in [8, 80, 240] {
            let messages = (0..<n).map { i in
                let reply = "**Here is take \(i).** Try this: " + String(repeating: "Move the opening shot closer. ", count: 10)
                    + (i == n - 1 ? "" : "\nnext: Edit it | Write a script")
                return i.isMultiple(of: 2) ? ChatMessage(role: .user, text: "What about my cut number \(i)?")
                    : ChatMessage(role: .claude, text: reply)
            }
            let log = ChatLog(conversation: UUID().uuidString, messages: messages, agent: "codex")
            try JSONEncoder().encode(log).write(to: ClaudeChat.file(root))
            let flow = StartFlow()
            flow.chat = ClaudeChat(session: root)
            flow.draft = "What is next?"
            flow.send()
            await flow.settled()
            try #require(flow.stage == .answering && flow.chat?.messages.count == n)
            let view = AnyView(StartPanel(video: nil, flow: flow)).environment(app).frame(width: 900, height: 720)
            let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 900, height: 720),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            var times: [Double] = []
            for i in 0..<11 {
                let ms = ChatBench.ms {
                    let host = NSHostingView(rootView: view)
                    host.frame = NSRect(x: 0, y: 0, width: 900, height: 720)
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    host.display()
                    window.contentView = nil
                }
                if i >= 3 { times.append(ms) }
            }
            print("BENCH Home mount \(n): \(ChatBench.stats(times))")
        }
    }
}
