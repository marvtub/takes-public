import Foundation
import Testing
@testable import Takes

/// The phone's Home (PhoneHome.swift): one message becomes work on a video, a new video or a
/// question, by the Mac's own router, through the routes the phone calls. No agent and no network:
/// the small agent that reads a message fails here, so the plain rules decide.
@MainActor
struct PhoneHomeTests {
    let root: URL
    let server: PhoneServer

    final class Calls {
        var opened: [(URL, String?)] = []
        var made: [String] = []
        var scripts: [String] = []
        var answers: [(String, Bool)] = []
        var stops = 0
    }
    let calls = Calls()

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "phone-home-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root.appending(path: "Inbox"), withIntermediateDirectories: true)
        server = PhoneServer(root: root, demo: true)
        let home = server.homeFlow()
        home.flow.agent = { _ in AgentReply(error: "no agent in a test") }
        let calls = calls, root = root
        home.actions = PhoneHome.Actions(
            open: { session, message, _, _ in calls.opened.append((session, message)); return nil },
            new: { title, _, _, _, _ in calls.made.append(title); return root.appending(path: "Inbox/new") },
            script: { text in calls.scripts.append(text); return root.appending(path: "Inbox/new") },
            answer: { message, _, first in calls.answers.append((message, first)) },
            stop: { calls.stops += 1 })
    }

    @discardableResult
    func session(_ title: String, script: String = "A script with some words in it.", published: Bool = false) throws -> String {
        let folder = "Inbox/" + Library.slug(title)
        let s = root.appending(path: folder)
        try FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
        let d = SessionDoc(url: s)
        d.meta = SessionMeta(title: title, createdAt: Date(), named: true)
        if published { d.meta.published = [Post(platform: "LinkedIn", at: Date())] }
        d.save()
        try script.write(to: s.appending(path: "script.md"), atomically: true, encoding: .utf8)
        return folder
    }

    func call(_ body: [String: String]? = nil, _ path: String = "/api/home") async throws -> (Int, [String: Any]) {
        var r = PhoneRequest(method: body == nil ? "GET" : "POST", path: path, query: [:])
        if let body { r.body = try JSONEncoder().encode(body) }
        guard case .json(let data, let status) = await server.respond(r) else { return (0, [:]) }
        return (status, try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
    }

    @Test func listsTheOpenVideosAndExamplesMadeFromThem() async throws {
        let berlin = try session("Berlin vlog")
        try session("Old one", published: true)
        let (status, info) = try await call()
        #expect(status == 200)
        let videos = info["videos"] as? [[String: Any]] ?? []
        #expect(videos.map { $0["session"] as? String } == [berlin])
        #expect(videos.first?["status"] as? String == "Script")
        let examples = info["examples"] as? [[String: Any]] ?? []
        #expect(examples.contains { $0["session"] as? String == berlin })
        #expect(examples.last?["label"] as? String == "Script a new video")
        #expect(info["asked"] == nil)
    }

    @Test func aTaggedVideoOpensWithTheWordsInItsChat() async throws {
        let berlin = try session("Berlin vlog")
        let (_, a) = try await call(["text": "Make the hook shorter @Berlin vlog", "tags": berlin])
        #expect(a["stage"] as? String == "opened")
        #expect((a["session"] as? [String: Any])?["id"] as? String == berlin)
        #expect(a["tab"] as? String == "chat")
        #expect(calls.opened.count == 1)
        #expect(calls.opened.first?.1?.hasPrefix("Make the hook shorter") == true)
    }

    /// Only a tag: the video opens where it was, and nothing goes to its chat.
    @Test func onlyATagOpensTheVideoAndSaysNothing() async throws {
        let berlin = try session("Berlin vlog")
        let (_, a) = try await call(["text": "@Berlin vlog", "tags": berlin])
        #expect(a["stage"] as? String == "opened")
        #expect(a["tab"] == nil)
        #expect(calls.opened.first?.1 == nil)
    }

    @Test func twoVideosThatFitAskWhichAndAPickOpensIt() async throws {
        try session("Berlin vlog")
        let tokyo = try session("Tokyo vlog")
        let (_, a) = try await call(["text": "Rewrite the script"])
        #expect(a["stage"] as? String == "asking")
        #expect(a["question"] as? String == "Which video?")
        #expect((a["options"] as? [[String: Any]])?.count == 2)
        #expect(calls.opened.isEmpty)
        let (_, b) = try await call(["action": "pick", "session": tokyo])
        #expect(b["stage"] as? String == "opened")
        #expect((b["session"] as? [String: Any])?["id"] as? String == tokyo)
        #expect(calls.opened.first?.1 == "Rewrite the script")
        // The same tap again: the question is closed, and nothing is sent twice.
        let (_, c) = try await call(["action": "pick", "session": tokyo])
        #expect(c["stage"] as? String == "failed")
        #expect(calls.opened.count == 1)
    }

    @Test func aNewVideoAndAPastedScriptMakeSessions() async throws {
        let (_, a) = try await call(["text": "Script a video about cheap lights"])
        #expect(a["stage"] as? String == "opened")
        #expect(a["tab"] as? String == "chat")
        #expect(calls.made == ["Cheap lights"])
        let (_, b) = try await call(["text": "One.\nTwo.\nThree.\nFour."])
        #expect(b["tab"] as? String == "script")
        #expect(calls.scripts == ["One.\nTwo.\nThree.\nFour."])
    }

    @Test func aQuestionIsAnsweredOnHomeAndStartOverEndsTheThread() async throws {
        try session("Berlin vlog")
        let (_, a) = try await call(["text": "Which post did best?"])
        #expect(a["stage"] as? String == "answering")
        #expect(calls.answers.map(\.1) == [true])
        var (_, info) = try await call()
        #expect(info["asked"] as? String == "Which post did best?")
        // The next question goes on in the same conversation.
        _ = try await call(["text": "And why?"])
        #expect(calls.answers.map(\.1) == [true, false])
        _ = try await call(["action": "over"])
        #expect(calls.stops == 1)
        (_, info) = try await call()
        #expect(info["asked"] == nil)
    }

    /// The app could not take the words: the phone hears why, and the Mac keeps no half-sent text.
    @Test func aRouteThatFailsSaysWhy() async throws {
        let berlin = try session("Berlin vlog")
        server.homeFlow().actions.open = { _, _, _, _ in "That video’s chat is busy. Try again when it finishes." }
        let (_, a) = try await call(["text": "Trim it @Berlin vlog", "tags": berlin])
        #expect(a["stage"] as? String == "failed")
        #expect(a["error"] as? String == "That video’s chat is busy. Try again when it finishes.")
        #expect(server.homeFlow().flow.draft.isEmpty)
    }

    @Test func anEmptyMessageAndAnUnknownVideoAreRefused() async throws {
        #expect(try await call(["text": "  "]).0 == 400)
        #expect(try await call(["action": "pick", "session": "../../etc"]).0 == 404)
        // No posting goal without the app.
        #expect(try await call(["action": "log"], "/api/camp").0 == 404)
    }

    @Test func thePhonesHomeHasItsOwnChat() {
        #expect(PhoneServer.lane("board:start") == PhoneHome.board)
        #expect(PhoneHome.board != "start")
        #expect(PhoneHome.context.contains("card: <absolute path"))
    }

    @Test func aCampSaysWhereTheRoundIs() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var r = CampRound(2, .week, now: start)
        #expect(PhoneCamp(r, now: start).undo == false)
        r.log(at: start)
        let one = PhoneCamp(r, now: start)
        #expect(one.count == 1 && one.goal == 2 && one.undo && !one.won && !one.ended)
        r.log(at: start)
        #expect(PhoneCamp(r, now: start).won)
    }

    /// The chat's agent and model (2026-12-22). Only what must be refused is sent: a pick is a setting of this Mac.
    @Test func namesTheAgentAndRefusesUnknownOnes() async throws {
        let id = try session("Berlin vlog")
        func agent(_ body: [String: String]?) async throws -> (Int, [String: Any]) {
            var r = PhoneRequest(method: body == nil ? "GET" : "POST", path: "/api/chat/agent", query: ["id": id])
            if let body { r.body = try JSONEncoder().encode(body) }
            guard case .json(let data, let status) = await server.respond(r) else { return (0, [:]) }
            return (status, try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
        }
        let (status, info) = try await agent(nil)
        #expect(status == 200)
        #expect((info["agents"] as? [[String: Any]])?.filter { $0["on"] as? Bool == true }.count == 1)
        let models = info["models"] as? [[String: Any]] ?? []
        #expect(models.filter { $0["on"] as? Bool == true }.count == 1 && models.count <= PhoneAgents.most)
        #expect(try await agent(["agent": "nobody"]).0 == 400)
        #expect(try await agent(["model": "not-a-model"]).0 == 400)
        #expect(try await agent([:]).0 == 400)
    }

    /// Both apps say a step in the same words: the phone compiles this file (ios/project.yml).
    @Test func thePhoneCompilesTheMacsStepWords() throws {
        let yml = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../ios/project.yml"), encoding: .utf8)
        #expect(yml.contains("../Sources/Takes/StepWords.swift"))
    }
}
