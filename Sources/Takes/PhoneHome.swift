import Foundation

// The phone's Home (2026-12-22): the Mac's start screen, for the first screen of the iPhone app.
// One message: Takes works out if it is work on a video, a new video or a question. The rules are
// the Mac's own StartFlow and StartRouter (Start.swift). The phone has its own flow and its own
// chat, so a question on the phone never replaces the thread on the Mac's Home. Public.

/// What the phone's Home shows before you ask: your videos and the examples made from them.
struct PhoneHomeInfo: Codable {
    struct Video: Codable, Hashable {
        /// The session's id, as in /api/sessions.
        var session: String
        var title: String
        /// The furthest it got: "3 cuts", "2 takes", "Script".
        var status: String
        /// The video its picture is a frame of (/thumb).
        var picture: String?
    }
    struct Example: Codable, Hashable {
        var label: String
        var words: String
        /// The session its words are about.
        var session: String?
    }
    var videos: [Video]
    var examples: [Example]
    /// The question of the thread that is still open, to go back to it.
    var asked: String?
    /// The posting goal of the Mac's Basecamp. Nil: no goal, or Plan is off.
    var camp: PhoneCamp?
}

/// The Basecamp round as the phone's Home shows it.
struct PhoneCamp: Codable, Hashable {
    var goal: Int
    var count: Int
    /// "1 of 3 posts".
    var progress: String
    /// "Dec 22 – Dec 28", or "Open goal".
    var dates: String
    var won: Bool
    var ended: Bool
    /// There is a check-in to take back.
    var undo: Bool

    init(_ r: CampRound, now: Date = .now) {
        goal = r.goal
        count = r.count
        progress = r.progress
        dates = r.dates
        won = r.won
        ended = r.ended(now)
        undo = r.manual > 0
    }
}

/// What came of a message.
struct PhoneHomeAnswer: Codable {
    struct Option: Codable, Hashable {
        var session: String
        var label: String
    }
    /// "answering": the reply comes in the chat board:start. "asking": which video? "opened": a
    /// session took it. "failed": the words go back into the box.
    var stage: String
    var question: String? = nil
    var options: [Option]? = nil
    var session: PhoneSession? = nil
    /// Where the opened session shows the result: "chat", "script" or nil (as it was).
    var tab: String? = nil
    var error: String? = nil
}

@MainActor
final class PhoneHome {
    /// The board name of the phone's own chat. It hears the same as the Mac's Home, and that the answer shows on a phone.
    static let board = "phone-start"
    /// How the phone names it.
    static let chatID = "board:start"

    let flow = StartFlow()
    /// What the last route did, for the answer to the phone.
    private var opened: (session: URL, tab: String?)?
    private var failure: String?

    /// The app's side of a route. A test counts the calls.
    struct Actions {
        /// Your words go to that video's chat; nil: only open it. A text back is why it could not.
        var open: @MainActor (_ session: URL, _ message: String?, _ shown: String?, _ history: HomeConversation?) -> String? = { _, _, _, _ in nil }
        /// A new session with this title, with the words in its chat.
        var new: @MainActor (_ title: String, _ named: Bool, _ message: String, _ shown: String, _ history: HomeConversation?) -> URL? = { _, _, _, _, _ in nil }
        /// A new session with a pasted script.
        var script: @MainActor (_ text: String) -> URL? = { _ in nil }
        var answer: @MainActor (_ message: String, _ shown: String, _ first: Bool) -> Void = { _, _, _ in }
        var stop: @MainActor () -> Void = {}
    }
    var actions = Actions()

    init() {
        ClaudeChat.boardContexts[Self.board] = { Self.context }
        flow.actions = StartActions(
            ready: { true },
            open: { [weak self] session, _, message, shown in
                guard let self else { return false }
                failure = actions.open(session, message, shown, flow.history)
                if failure == nil { opened = (session, message == nil ? nil : "chat") }
                return failure == nil
            },
            new: { [weak self] title, named, message, shown in
                guard let self, let s = actions.new(title, named, message, shown, flow.history) else { return false }
                opened = (s, "chat")
                return true
            },
            script: { [weak self] text in
                guard let self, let s = actions.script(text) else { return false }
                opened = (s, "script")
                return true
            },
            answer: { [weak self] message, shown, first in self?.actions.answer(message, shown, first) },
            stop: { [weak self] in self?.actions.stop() })
    }

    static let context = StartAnswer.context + """
     The user is on the Takes app on an iPhone: the cards and the next lines show under your words \
    there, and there is no player beside the chat. The user may be away from the Mac: never count on \
    them seeing anything on its screen.
    """

    /// `tags`: the videos picked on the phone, whose "@Title" is in the text.
    func say(_ text: String, tags: [URL] = []) async -> Stage {
        opened = nil
        failure = nil
        guard flow.stage != .thinking else { return .failed("Takes is still reading your last message") }
        if flow.stage == .answering, flow.chat?.running == true { return .failed("Takes is still replying") }
        // The names in the text say which videos: the picked ones first, for two videos with one name.
        let first = Set(tags.map(\.standardizedFileURL))
        flow.picker.picked = (flow.videos.filter { first.contains($0.url.standardizedFileURL) }
            + flow.videos.filter { !first.contains($0.url.standardizedFileURL) }).map(\.mention)
        flow.draft = text
        flow.send()
        await flow.settled()
        return stage
    }

    /// The answer to "Which video?".
    func pick(_ session: URL) -> Stage {
        opened = nil
        failure = nil
        guard case .asking(_, let options) = flow.stage,
              let o = options.first(where: { $0.session.standardizedFileURL == session.standardizedFileURL }) else {
            return .failed("That question is not open any more")
        }
        flow.pick(o)
        return stage
    }

    func startOver() {
        flow.draft = ""
        flow.startOver()
    }

    enum Stage: Equatable {
        case answering
        case asking(String, [StartFlow.Option])
        case opened(URL, tab: String?)
        case failed(String)
    }

    private var stage: Stage {
        if let opened { return .opened(opened.session, tab: opened.tab) }
        // The flow put the words back into its field: the phone keeps its own copy.
        flow.draft = ""
        if let failure { return .failed(failure) }
        switch flow.stage {
        case .answering: return .answering
        case .asking(let q, let o): return .asking(q, o)
        case .idle, .thinking: return .failed("Takes could not do that. Try again.")
        }
    }
}

extension PhoneServer {
    /// The phone's Home in this app, made on first use.
    @MainActor func homeFlow() -> PhoneHome {
        if let home { return home }
        let h = PhoneHome()
        h.flow.chat = appModel?.chats.boardChat(PhoneHome.board)
        h.actions = PhoneHome.Actions(
            open: { [weak self] session, message, shown, history in
                guard let self, let app = self.appModel else { return "Takes is not ready" }
                guard FileManager.default.fileExists(atPath: session.path), let meta = Store.readMeta(session) else {
                    return "That video is not there any more"
                }
                guard let message else { return nil }
                let chat = app.chats.chat(session)
                // A busy chat queues only raw text, as on the Mac: the history would read as the ask.
                if history != nil, chat.running { return "That video’s chat is busy. Try again when it finishes." }
                chat.sendFromHome(message, title: meta.title, shown: shown, history: history, origin: Self.origin([:]))
                return nil
            },
            new: { [weak self] title, named, message, shown, history in
                guard let self, let app = self.appModel, let s = self.makeSession(project: nil, title: title, named: named) else { return nil }
                app.chats.chat(s).sendFromHome(message, title: title, shown: shown, history: history, origin: Self.origin([:]))
                return s
            },
            script: { [weak self] text in
                guard let self, let s = self.makeSession(project: nil, title: "", named: false) else { return nil }
                guard (try? text.write(to: s.appending(path: "script.md"), atomically: true, encoding: .utf8)) != nil else { return nil }
                return s
            },
            answer: { [weak self, weak h] message, shown, first in
                guard let chat = self?.appModel?.chats.boardChat(PhoneHome.board), let h else { return }
                if first { chat.reset() }
                h.flow.chat = chat
                let recent = StartRouter.smallTalk(message) || ClaudeChat.isCompact(message) ? "" : StartAnswer.recent(h.flow.videos)
                chat.send(recent + message, title: "Home", onStage: nil, origin: Self.origin([:]), shown: shown)
            },
            stop: { [weak self] in self?.appModel?.chats.existingBoardChat(PhoneHome.board)?.stop() })
        home = h
        return h
    }

    /// The routes of the phone's Home, or nil when the request is not one of them.
    func homeRoutes(_ req: PhoneRequest) async -> PhoneResponse? {
        guard req.path == "/api/home" || req.path == "/api/camp" else { return nil }
        let b = (try? JSONDecoder().decode([String: String].self, from: req.body)) ?? [:]
        switch (req.method, req.path) {
        case ("GET", "/api/home"):
            let h = await loadHome()
            return .encode(await MainActor.run { self.homeInfo(h) })
        case ("POST", "/api/home"):
            // {"text", "tags": session ids, one a line} | {"action": "pick", "session"} | {"action": "over"}
            if b["action"] == "over" {
                await MainActor.run { self.homeFlow().startOver() }
                return .encode(["ok": true])
            }
            if b["action"] == "pick" {
                guard let s = session(b["session"]) else { return .error(404, "No such session") }
                return .encode(await MainActor.run { self.homeAnswer(self.homeFlow().pick(s)) })
            }
            let text = (b["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .error(400, "The message is empty") }
            let h = await loadHome()
            let tags = (b["tags"] ?? "").split(separator: "\n").compactMap { session(String($0)) }
            let stage = await h.say(text, tags: tags)
            return .encode(await MainActor.run { self.homeAnswer(stage) })
        case ("POST", "/api/camp"):
            // {"action": "log" | "undo" | "done"}: the check-in of the Mac's Home (Basecamp).
            return await MainActor.run { self.campAction(b["action"]) }
        default:
            return nil
        }
    }

    /// The videos are read off the main thread, as on the Mac's Home.
    private func loadHome() async -> PhoneHome {
        let (h, sessions) = await MainActor.run { (self.homeFlow(), self.appModel?.library.grouped.values.flatMap { $0 }) }
        let list = sessions ?? homeSessions()
        let videos = await Task.detached(priority: .userInitiated) { StartVideos.load(list) }.value
        await MainActor.run { h.flow.videos = videos }
        return h
    }

    /// Without the app (the demo, a test): the sessions on disk.
    private func homeSessions() -> [SessionSummary] {
        let fm = FileManager.default
        func folders(_ u: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
                .filter { $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix("_") }
        }
        return folders(libraryRoot).flatMap(folders).compactMap { s in
            Store.readMeta(s).map { SessionSummary(url: s, title: $0.title, createdAt: $0.createdAt, takeCount: Set($0.takes.map(\.number)).count,
                                                     posts: $0.published ?? [], archived: $0.archived == true) }
        }
    }

    private func homeID(_ u: URL) -> String {
        String(u.standardizedFileURL.path.dropFirst(libraryRoot.standardizedFileURL.path.count + 1))
    }

    @MainActor private func homeInfo(_ h: PhoneHome) -> PhoneHomeInfo {
        let videos = h.flow.videos
        // A thread outlives the phone's screen, not a restart of the Mac app.
        let asked = h.flow.stage == .answering ? h.flow.asked : nil
        return PhoneHomeInfo(
            videos: videos.map { .init(session: homeID($0.url), title: $0.title, status: $0.status, picture: $0.picture?.path) },
            examples: StartExamples.make(videos).map { .init(label: $0.label, words: $0.words, session: $0.video.map { homeID($0.url) }) },
            asked: asked, camp: camp())
    }

    @MainActor private func homeAnswer(_ stage: PhoneHome.Stage) -> PhoneHomeAnswer {
        switch stage {
        case .answering: return PhoneHomeAnswer(stage: "answering")
        case .asking(let q, let options):
            return PhoneHomeAnswer(stage: "asking", question: q, options: options.map { .init(session: homeID($0.session), label: $0.label) })
        case .opened(let s, let tab):
            return PhoneHomeAnswer(stage: "opened", session: phoneSession(s.standardizedFileURL), tab: tab)
        case .failed(let why): return PhoneHomeAnswer(stage: "failed", error: why)
        }
    }

    // MARK: Basecamp

    @MainActor private var basecamp: Basecamp? {
        // The library's own URL: the Mac's Home asks with the same one and must get the same round.
        guard let app = appModel, Plugins.isInstalled("consistency") else { return nil }
        return Basecamp.shared(app.library.root)
    }

    @MainActor private func camp() -> PhoneCamp? {
        guard let camp = basecamp, let app = appModel, let r = camp.round, !r.dismissed else { return nil }
        // Posts that went out since: the Mac's Home counts them when it shows, and it may not show now.
        if r.count < r.goal { camp.sync(r.publications(app.library.grouped, now: .now)) }
        return camp.round.map { PhoneCamp($0) }
    }

    @MainActor private func campAction(_ action: String?) -> PhoneResponse {
        guard let camp = basecamp, camp.round != nil else { return .error(404, "No posting goal") }
        switch action {
        case "log": camp.log()
        case "undo": camp.undo()
        case "done": camp.dismiss()
        default: return .error(400, "Log, undo or done?")
        }
        return .encode(["ok": true])
    }
}
