import AppKit
import SwiftUI
import Testing
@testable import Takes

struct NimoTests {
    @Test func homeBadgeAndAssistantUseTheAppName() {
        #expect(NimoPose.assistantName == "Takes")
        #expect(NimoPose.idle.spokenLabel == "Takes")
        #expect(NimoPose.editing.spokenLabel == "Takes, Editing")
        #expect(StartAnswer.context.hasPrefix("You are Takes,"))
    }

    @Test func homeShowsWhatTheChatIsDoing() {
        #expect(NimoPose.activity(.idle, tool: "publish edit") == .idle)
        #expect(NimoPose.activity(.thinking, tool: nil) == .thinking)
        #expect(NimoPose.activity(.working, tool: "list sessions") == .finding)
        #expect(NimoPose.activity(.working, tool: "get session") == .reading)
        #expect(NimoPose.activity(.working, tool: "check_edit · intro.mp4") == .watching)
        #expect(NimoPose.activity(.working, tool: "render edit") == .editing)
        #expect(NimoPose.activity(.writing, tool: nil) == .writing)
    }

    @Test func onlyCompletedTakesWritesCount() {
        var p = ChatParser([])
        p.nimo = NimoSignals()
        p.consume(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"a","name":"mcp__takes__publish_edit","input":{}},{"type":"tool_use","id":"b","name":"mcp__takes__set_storyboard","input":{}}]}}"#)
        #expect(p.nimo?.wins.isEmpty == true)
        p.consume(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"b","content":[{"type":"text","text":"{\"shots\":2,\"ids\":[1,2],\"drawing\":2}"}]}]}}"#)
        p.consume(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","content":"{\"edit\":\"edits/demo-v2.mp4\",\"version\":2,\"recipe\":\"edits/demo-v2.recipe.json\"}"}]}}"#)
        p.consume(#"{"type":"result","is_error":false}"#)
        #expect(p.nimo?.wins.map(\.pose) == [.board, .cut])
    }

    @Test func draftAndPublicationAreSeparate() {
        var p = ChatParser([])
        p.nimo = NimoSignals()
        p.consume(#"{"type":"item.completed","item":{"id":"a","type":"mcp_tool_call","server":"takes","tool":"set_post","arguments":{"text":"Hello"},"status":"completed","result":{"content":[{"type":"text","text":"{\"file\":\"posts/linkedin.md\",\"text\":\"Hello\",\"status\":\"draft\"}"}]}}}"#)
        #expect(p.nimo?.wins == [NimoWin(pose: .draft)])
        p.consume(#"{"type":"item.completed","item":{"id":"b","type":"mcp_tool_call","server":"takes","tool":"set_post_status","arguments":{"action":"published","platform":"YouTube"},"status":"completed","result":{"content":[{"type":"text","text":"{\"published\":[{\"platform\":\"X\",\"at\":\"old\"},{\"platform\":\"YouTube\",\"at\":\"now\"}]}"}]}}}"#)
        #expect(p.nimo?.wins == [NimoWin(pose: .draft), NimoWin(pose: .post, platforms: ["youtube"])])
    }

    @Test func piWritesTheStyleOnlyOnce() {
        var p = ChatParser([], adapter: PiAdapter())
        p.nimo = NimoSignals()
        let start = #"{"type":"tool_execution_start","toolCallId":"a","toolName":"mcp__takes","args":{"tool":"takes_library","args":{"action":"create_style"}}}"#
        let end = #"{"type":"tool_execution_end","toolCallId":"a","isError":false,"result":{"content":[{"type":"text","text":"{\"style\":\"Mint\",\"library\":\"style:Mint\",\"path\":\"styles/Mint\"}"}]}}"#
        for line in [start, end, end, start, end] { p.consume(line) }
        #expect(p.nimo?.wins == [NimoWin(pose: .style)])
    }

    @Test func proseErrorsAndAbandonedToolsNeverCelebrate() {
        var p = ChatParser([])
        p.nimo = NimoSignals()
        p.consume(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Post published"},{"type":"tool_use","name":"mcp__takes__set_storyboard","id":"a"},{"type":"tool_use","name":"mcp__takes__publish_edit","id":"b"}]}}"#)
        p.consume(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","is_error":true,"content":"{\"shots\":2,\"ids\":[1,2]}"}]}}"#)
        p.consume(#"{"type":"item.completed","item":{"id":"c","type":"mcp_tool_call","server":"other","tool":"set_storyboard","status":"completed","result":{"shots":2,"ids":[1,2]}}}"#)
        p.closeOpen()
        #expect(p.nimo?.wins.isEmpty == true)
        var signals = NimoSignals()
        for args: [String: Any] in [["status":"scheduled"], ["action":"stats"], ["action":"published", "published":false]] {
            signals.begin("id", "set_post_status", args)
            signals.end("id", result: ["status":"posted", "platform":"LinkedIn"], failed: false)
        }
        for args: [String: Any] in [["media":"edit.mp4"], ["text":"Alternate", "variant":"B"]] {
            signals.begin("id", "set_post", args)
            signals.end("id", result: ["text":"Old post", "file":"posts/x.md", "status":"draft"], failed: false)
        }
        signals.begin("id", "publish_edit", [:]); signals.end("id", result: ["edit":"edits/x-v1.mp4"], failed: false)
        #expect(signals.wins.isEmpty)
    }

    @MainActor @Test func adjacentPublicationsShareACrownAndStopClearsTheQueue() {
        let celebration = NimoCelebration()
        celebration.show([NimoWin(pose: .post, platforms: ["x"])])
        celebration.show([NimoWin(pose: .post, platforms: ["linkedin"]), NimoWin(pose: .style)])
        #expect(celebration.current == NimoWin(pose: .post, platforms: ["x", "linkedin"]))
        celebration.clear()
        #expect(celebration.current == nil)
    }

    @MainActor @Test func theBadgeHasOneFaceAndStillPoses() throws {
        let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 58, height: 58), styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let actor = NimoView(frame: NSRect(x: 0, y: 0, width: 57, height: 57))
        win.contentView = actor
        defer { win.contentView = nil }
        func layers(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(layers) }
        let layer = try #require(actor.layer)
        let props = ["ground", "bulb", "searcher", "book", "lid", "clap", "nearhand", "cut", "board", "draft", "post", "style"]
        for (pose, prop) in zip(NimoPose.allCases, props) {
            actor.show(pose, still: false)
            let active = layers(layer)
            #expect(active.contains { $0.name == prop })
            #expect(active.filter { $0.name == "eye" }.count == 2)
            #expect(active.contains { $0.animationKeys()?.isEmpty == false })
            if pose == .thinking {
                let bulb = try #require(active.first { $0.name == "bulb" })
                #expect(bulb.animation(forKey: "opacity")?.repeatCount == 0)
                actor.show(.thinking, still: false)
                #expect(layers(layer).contains { $0 === bulb })
            }
            actor.show(pose, still: true)
            #expect(layers(layer).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
            #expect(layers(layer).contains { $0.name == prop })
        }
    }
}
