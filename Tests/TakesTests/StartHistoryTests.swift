import Testing
@testable import Takes

@MainActor struct StartHistoryTests {
    @Test func nimoFollowsTheCurrentTurnNotThePreviousReply() {
        #expect(StartNimo.mood(.idle, chat: .writing) == .idle)
        #expect(StartNimo.mood(.thinking, chat: .idle) == .thinking)
        #expect(StartNimo.mood(.asking("Which video?", []), chat: .working) == .idle)
        #expect(StartNimo.mood(.answering, chat: nil) == .thinking)
        for mood: LiveMascot.Mood in [.thinking, .writing, .working, .idle] {
            #expect(StartNimo.mood(.answering, chat: mood) == mood)
        }
        #expect(LiveMascot.mood(running: true, last: ChatMessage(role: .tool, text: "Reading", done: false)) == .working)
        #expect(LiveMascot.mood(running: true, last: ChatMessage(role: .claude, text: "Hello", done: false)) == .writing)
    }

    @Test func recentRowsIgnoreToolsAndKeepOriginalMessages() {
        let rows = (0..<105).map { ChatMessage(role: $0 == 0 ? .user : .claude, text: "\($0)") }
        let messages = rows.flatMap { [$0, ChatMessage(role: .tool, text: "hidden")] }
        let recent = StartHistory(messages)
        #expect(recent.rows == Array(rows.suffix(12)))
        #expect(recent.earlier == 93)
        #expect(recent.hasUser)
        #expect(recent.lastReply == rows.last)
        let expanded = StartHistory(messages, limit: 52)
        #expect(expanded.rows == Array(rows.suffix(52)))
        #expect(Array(expanded.rows.suffix(12)) == recent.rows)
        #expect(StartHistory(messages, limit: 132).earlier == 0)
    }

    @Test func previewSurvivesOutsideWindowAndEmptyHistoryHasNoFallbackReply() {
        let reply = ChatMessage(role: .claude, text: "Video")
        let errors = (0..<20).map { ChatMessage(role: .error, text: "\($0)") }
        let history = StartHistory([reply] + errors)
        #expect(history.lastReply == reply)
        #expect(!history.hasUser)
        #expect(history.rows == Array(errors.suffix(12)))
        let empty = StartHistory([ChatMessage(role: .tool, text: "hidden")])
        #expect(empty.rows.isEmpty)
        #expect(empty.lastReply == nil)
        #expect(empty.earlier == 0)
    }
}
