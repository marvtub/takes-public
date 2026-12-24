import AppKit
import Network
import SwiftUI

// Claude in the app (2026-09-30). One Claude Code conversation per session, run by the real
// `claude` CLI on this Mac in print mode: `claude -p --output-format stream-json`. Each message
// starts the CLI once and resumes the same conversation id, so it is the same Claude as in the
// terminal: same login, skills, MCP servers and settings. It runs in the user's working folder
// (your notes repo, where the video skills live) and is told which session folder it belongs to.
//
// The conversation id and what the panel shows are kept in <session>/.claude-chat.json. "New
// conversation" moves it to <session>/.claude-chats/, where the history menu finds it again; a past
// conversation resumes the same Claude Code conversation id. The Performance board keeps its chat
// the same way in Application Support/Takes. All of it survives a quit.
//
// Since 2026-10-11 the chat also runs on Codex, since 2026-10-12 on pi (ChatAgents.swift). Since 2026-10-12 this file names no
// agent: the CLI's arguments and output lines are its ChatAdapter's (Agents/ChatAdapters.swift).

struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    enum Role: String, Codable, Sendable { case user, claude, tool, error }
    var id = UUID()
    var role: Role
    var text: String
    /// Tool calls: the tool's id, so its result can mark it done.
    var toolID: String?
    var done = true
    /// Tool calls: the tool said it failed. The timeline shows the step as a dead end.
    var failed: Bool?
    /// When it was sent or came in. Optional: messages from before 2026-10-03 have none.
    var at: Date? = Date()

    /// The toolID of a line that says a job ended (Jobs.swift): its own tick line, never folded.
    static let jobNote = "takes-job"
    var isJobNote: Bool { role == .tool && toolID == Self.jobNote }
    /// The toolID of a line for something the user did on a board (ClaudeChat.action): a button,
    /// a toggle, a refresh and what came of it. Finished updates fold with the steps (2026-11-09).
    static let actionNote = "takes-action"
    var isActionNote: Bool { role == .tool && toolID == Self.actionNote }
    /// A line of its own in the conversation, not a step of the agent's run.
    var isOwnLine: Bool { isJobNote || (isActionNote && (!done || failed == true)) }

    init(role: Role, text: String, toolID: String? = nil, done: Bool = true) {
        self.role = role; self.text = text; self.toolID = toolID; self.done = done
    }

    /// A time in another date format reads as none: it must never lose the whole chat.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        toolID = try c.decodeIfPresent(String.self, forKey: .toolID)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? true
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed)
        at = try? c.decodeIfPresent(Date.self, forKey: .at)
    }
}

struct ChatLog: Codable {
    var conversation: String
    /// False until the CLI made the conversation; then later messages resume it.
    var started = false
    var messages: [ChatMessage] = []
    /// When the last message came. Optional: logs from before 2026-10 have none.
    var updated: Date?
    /// How full Claude's context was after the last reply. Optional: added 2026-10-01.
    var context: ChatContext?
    /// Messages sent while Claude worked that have not gone out yet. Kept on disk, so a quit or a
    /// crash does not lose them: the chat sends them when it loads (2026-10-03).
    var pending: [String]?
    /// What the user typed and has not sent yet. Kept on disk, so it stays through tab and session
    /// switches, a closed panel and a quit (2026-10-04).
    var draft: String?
    /// The agent this conversation runs on (ChatAgents.swift): "claude", "codex" or "pi". Nil: Claude Code
    /// (logs from before 2026-10-11).
    var agent: String?
    /// Codex's own thread id, which `codex exec resume` takes. Claude Code uses `conversation`.
    var thread: String?
    /// What the user did on the board since their last message (ClaudeChat.action), oldest first.
    /// The agent gets them with the next message, so it knows what the user saw (2026-10-19).
    var actions: [String]?
}

/// Tokens in Claude's context window, from the usage the CLI reports with each reply.
struct ChatContext: Codable, Hashable {
    var used: Int
    var window: Int
    var fraction: Double { window > 0 ? Double(used) / Double(window) : 0 }
    /// The panel shows the meter from here on.
    static let showAt = 0.2

    /// "68k".
    static func short(_ n: Int) -> String { n >= 1000 ? "\(n / 1000)k" : "\(n)" }
}

/// A conversation in the history menu.
struct PastChat: Identifiable, Hashable {
    let file: URL
    let title: String
    let date: Date?
    let count: Int
    var id: URL { file }
}

/// Cuts Claude's output into lines, off the main thread. A tool result with a picture is one line
/// of up to 1.4 MB (a Read of a still); the chat only needs which tools finished, so such a line
/// becomes a small one with just their ids. One per process; the pipe calls it on one thread at a time.
final class StreamLines: @unchecked Sendable {
    private var buffer = Data()
    private var scanned = 0
    private let lock = NSLock()

    func feed(_ data: Data) -> [String] {
        lock.withLock {
            buffer.append(data)
            var out: [String] = []
            var start = buffer.startIndex
            var i = buffer.startIndex + scanned
            while let nl = buffer[i...].firstIndex(of: 0x0A) {
                let line = Self.shrink(String(decoding: buffer[start..<nl], as: UTF8.self))
                if !line.isEmpty { out.append(line) }
                start = nl + 1
                i = start
            }
            buffer.removeSubrange(buffer.startIndex..<start)
            scanned = buffer.count
            return out
        }
    }

    static func shrink(_ line: String) -> String {
        // Discard invisible deltas on the pipe's thread, before they can queue UI work.
        if line.hasPrefix(#"{"type":"tool_execution_update""#) { return "" }
        if line.hasPrefix(#"{"type":"message_update""#),
           let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
           let event = o["assistantMessageEvent"] as? [String: Any],
           let type = event["type"] as? String,
           ["thinking_start", "thinking_delta", "thinking_end", "toolcall_start", "toolcall_delta", "toolcall_end"].contains(type) { return "" }
        guard line.utf8.count > 64_000 else { return line }
        // Tool results and the final transcript may contain images; the UI needs only completion metadata.
        if line.hasPrefix(#"{"type":"tool_execution_end""#) || line.hasPrefix(#"{"type":"agent_end""#),
           let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: o.filter { ["type", "toolCallId", "isError", "parent_tool_use_id"].contains($0.key) }) {
            return String(decoding: data, as: UTF8.self)
        }
        guard line.hasPrefix(#"{"type":"user""#) else { return line }
        func ids(_ key: String) -> [String] {
            let pattern = "\"\(key)\":\"([^\"]+)\""
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap {
                Range($0.range(at: 1), in: line).map { String(line[$0]) }
            }
        }
        let parent = ids("parent_tool_use_id").first
        let blocks = ids("tool_use_id").map { ["type": "tool_result", "tool_use_id": $0] }
        var o: [String: Any] = ["type": "user", "message": ["content": blocks]]
        if let parent { o["parent_tool_use_id"] = parent }
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return line }
        return String(decoding: d, as: UTF8.self)
    }
}

/// Turns the agent CLI's output lines into chat messages. Pure, so tests can feed it lines. What each
/// line means is the agent's own (ChatAdapter in Agents/ChatAdapters.swift).
struct ChatParser {
    var messages: [ChatMessage]
    var nimo: NimoSignals?
    var receivedEvent = false
    var started = false
    var finished = false
    /// Claude Code: background tasks (agents, Bash) still running. Their end starts a turn by itself.
    var background = 0
    /// Claude Code: an answer came while no background task ran. An open process ends its run here.
    var settled = false
    /// The conversation compacted: its rules may be gone from it (the owner resets them).
    var compacted = false
    var context: ChatContext?
    /// The agent's own conversation id (Codex: from thread.started).
    var thread: String?
    /// Tokens this run used, all of them and the ones the agent wrote, for the usage counts
    /// (Usage.addTokens). Numbers from the agent's usage lines only, never from the messages.
    var spent = 0, spentOut = 0
    /// The agent whose lines these are. Nil: told by the line (Codex's types have a dot).
    let adapter: (any ChatAdapter)?

    init(_ messages: [ChatMessage], context: ChatContext? = nil, adapter: (any ChatAdapter)? = nil) {
        self.messages = messages
        self.context = context
        self.adapter = adapter
    }

    mutating func consume(_ line: String) {
        guard let data = line.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = o["type"] as? String else { return }
        receivedEvent = true
        // A subagent's own steps: the panel shows only the call that started it.
        if let parent = o["parent_tool_use_id"] as? String, !parent.isEmpty { return }
        let a: any ChatAdapter = adapter ?? (type.contains(".") ? CodexAdapter() : ClaudeAdapter())
        a.consume(type, o, into: &self)
    }

    /// Text or an error came after the last message the user sent.
    var answered: Bool {
        let start = messages.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0
        return messages[start...].contains { ($0.role == .claude && !$0.text.isEmpty) || $0.role == .error }
    }

    mutating func setUsed(_ n: Int) {
        context = ChatContext(used: n, window: context?.window ?? 200_000)
    }

    /// Ends every step still marked as running.
    mutating func closeOpen() {
        for i in messages.indices where !messages[i].done { messages[i].done = true }
    }

    /// "Read script.md", "Bash · ffmpeg -i …", "get_comments".
    static func describe(_ name: String, _ input: [String: Any]) -> String {
        let short = name.hasPrefix("mcp__") ? String(name.split(separator: "__").last ?? Substring(name)) : name
        let file = (input["file_path"] as? String ?? input["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
        let detail: String? = {
            switch name {
            case "Bash": return (input["description"] as? String) ?? (input["command"] as? String)
            case "Grep", "Glob": return input["pattern"] as? String
            case "Skill": return input["skill"] as? String
            case "Agent", "Task": return input["description"] as? String
            case "WebSearch": return input["query"] as? String
            default: return file
            }
        }()
        guard let detail, !detail.isEmpty else { return short.replacingOccurrences(of: "_", with: " ") }
        let one = detail.split(separator: "\n").first.map(String.init) ?? detail
        return "\(short) · \(one.count > 80 ? String(one.prefix(80)) + "…" : one)"
    }
}

/// What the panel draws: a message, or a run of tool calls in a row. Every run is one timeline
/// (ChatTimeline.swift); before 2026-10-12 only runs of three or more folded.
enum ChatItem: Identifiable, Hashable {
    case message(ChatMessage)
    case tools([ChatMessage])

    var id: UUID {
        switch self {
        case .message(let m): return m.id
        case .tools(let t): return t[0].id
        }
    }

    static let foldAt = 1

    static func group(_ messages: [ChatMessage]) -> [ChatItem] {
        var items: [ChatItem] = []
        var run: [ChatMessage] = []
        func flush() {
            if run.count >= foldAt { items.append(.tools(run)) } else { items += run.map(ChatItem.message) }
            run = []
        }
        for m in messages {
            if m.role == .tool && !m.isOwnLine { run.append(m) } else { flush(); items.append(.message(m)) }
        }
        flush()
        return items
    }

    /// One line for a finished run: "6 steps · computer, javascript tool".
    static func summary(_ tools: [ChatMessage]) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for t in tools {
            let name = t.text.components(separatedBy: " · ").first ?? t.text
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        let names = order.enumerated().sorted { (counts[$0.1]!, -$0.0) > (counts[$1.1]!, -$1.0) }.map(\.1)
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", …" : "")
        return "\(tools.count) steps · \(shown)"
    }
}

@MainActor
@Observable
final class ClaudeChat {
    /// The session folder; nil for the Performance board's chat.
    private(set) var session: URL?
    /// The open conversation, and the folder of past ones.
    private(set) var file: URL
    private(set) var archive: URL
    private(set) var messages: [ChatMessage] = [] { didSet { settle() } }
    /// Counts the messages sent: the panel scrolls to the bottom on each one.
    private(set) var sent = 0
    private(set) var running = false { didSet { settle() } }
    /// What the mascot does, and whether there is a conversation. Stored, and set only when they
    /// change: a view that shows just these does not redraw for each streamed word (2026-10-02).
    private(set) var mood: LiveMascot.Mood = .idle
    private(set) var hasMessages = false
    private(set) var context: ChatContext?
    /// A reply came while the panel was shut.
    var unread = false
    /// Changes when the conversation is swapped (new, past, other agent), so the agent line redraws.
    private(set) var agentTick = 0
    @ObservationIgnored private var log: ChatLog
    @ObservationIgnored private var process: Process?
    /// Claude Code's process, open between messages (ChatWarm). It is `process` while a run uses it.
    @ObservationIgnored private var warm: WarmClaude?
    /// Ends a run whose background tasks ended without a new turn (Warm.quiet).
    @ObservationIgnored private var quietEnd: Task<Void, Never>?
    /// The times of the run, for perf.txt (TurnClock).
    @ObservationIgnored private var clock: TurnClock?
    /// Whether the last Claude message had a note on what the user looks at (nil: not known, as
    /// after a launch). The note stays in the conversation, so its end needs a note too.
    @ObservationIgnored private var lookNoted: Bool?
    @ObservationIgnored private var parser: ChatParser?
    let celebration = NimoCelebration()
    private(set) var homeRequest = false
    @ObservationIgnored private var stderr = Data()

    nonisolated static func file(_ session: URL) -> URL { session.appending(path: ".claude-chat.json") }
    nonisolated static var boardFolder: URL { URL.applicationSupportDirectory.appending(path: "Takes") }
    /// What a plugin board tells its chat, by board name (Plugins/). Read on every send, so it can
    /// name what the board shows right now.
    static var boardContexts: [String: @MainActor () -> String] = [:]
    /// Board chats that come in a family (2026-11-10, a chat per goal): "goals.g-1" is the plugin goals' chat for
    /// "g-1" and hears its `chatFamily`. A family chat's name in two: "goals.g-1" is ("goals", "g-1"). Nil for a plain board name.
    nonisolated static func family(_ board: String) -> (name: String, key: String)? {
        guard let dot = board.firstIndex(of: "."), dot != board.startIndex else { return nil }
        let key = board[board.index(after: dot)...]
        return key.isEmpty ? nil : (String(board[..<dot]), String(key))
    }
    /// A goal may pick another model of the same agent (2026-11-12). The conversation and Settings stay put.
    static func turnModel(_ agent: ChatAgent, picked: String?) -> String {
        if let picked, !picked.isEmpty, agent == .pi || agent.models.contains(where: { $0.id == picked }) {
            return picked
        }
        return agent.model.id
    }
    /// What a plugin board's empty chat says, and the asks it offers (label, ask), by board name.
    /// Without one, the empty chat spoke about the Performance board's numbers (2026-10-07).
    static var boardIntros: [String: (title: String, line: String, asks: [(String, String)])] = [:]

    /// Which board a chat without a session belongs to: "board" (Performance) or "comments".
    let boardName: String

    init(session: URL?, board: String = "board") {
        self.session = session
        boardName = board
        let file = session.map(Self.file) ?? Self.boardFolder.appending(path: "\(board)-chat.json")
        self.file = file
        archive = session?.appending(path: ".claude-chats") ?? Self.boardFolder.appending(path: "\(board)-chats")
        let log = Self.load(file) ?? ChatLog(conversation: UUID().uuidString.lowercased())
        self.log = log
        messages = log.messages
        context = log.context
        queued = log.pending ?? []
        draft = log.draft ?? ""
        settle()
        // Messages that waited when Takes quit or crashed go out now, in the same conversation.
        if !queued.isEmpty { Task { @MainActor [weak self] in self?.sendPending() } }
    }

    /// The agent this conversation runs on: the one it started on. Before its first reply: the one
    /// picked for it in the chat's card, else the pick in Settings › Agents (ChatAgents.swift).
    var agent: ChatAgent {
        _ = agentTick
        if log.started { return ChatAgent(rawValue: log.agent ?? "") ?? .claude }
        return log.agent.flatMap(ChatAgent.init(rawValue:)) ?? ChatAgent.current
    }

    /// The CLI of this conversation's agent.
    var exePath: String? { agent.path }

    /// Picks the agent for this chat and the next ones. A conversation that started on the other
    /// agent cannot go on there: a new one starts, and the old one goes to the history. True then.
    /// `remember`: new conversations start on it too (false in tests, which run side by side).
    @discardableResult
    func switchAgent(to a: ChatAgent, remember: Bool = true) -> Bool {
        if remember { ChatAgent.current = a }
        defer { agentTick += 1 }
        guard !running else { return false }
        let fresh = log.started && agent != a
        if fresh { reset() }
        log.agent = a.rawValue
        save()
        return fresh
    }

    /// Tests point this at a fake codex.
    nonisolated(unsafe) static var codexOverride: String?

    /// Sends what is queued, if nothing runs.
    func sendPending() {
        // Only the app (or a test with a fake claude): a test run must never start the real one.
        guard Bundle.main.bundleURL.pathExtension == "app" || Self.claudeOverride != nil || Self.codexOverride != nil
                || !Agents.overrides.isEmpty else { return }
        guard !running, !queued.isEmpty, let claude = exePath else { return }
        // A rename since the last run: the title comes from the folder as it is now (2026-10-11).
        follow()
        let title = session.flatMap { Store.readMeta($0)?.title } ?? session?.lastPathComponent ?? boardName
        runQueued(claude: claude, title: title, onStage: nil, cutOff: true)
    }

    private func settle() {
        let m = currentMood
        if m != mood { mood = m }
        if hasMessages == messages.isEmpty { hasMessages = !messages.isEmpty }
        let cut = !running && messages.last?.role == .error && messages.last?.text == Self.cutOff
        if cut != wasCutOff { wasCutOff = cut }
    }

    nonisolated static func load(_ url: URL) -> ChatLog? {
        flushSaves()  // a log on its way to disk is the newest one
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ChatLog.self, from: data)
    }

    /// Logs go to disk on one queue, off the main thread (2026-11-06). The whole conversation is
    /// written each time: a 5,500-message board chat (1.5 MB) took 12-18 ms of the main thread on
    /// every send, board action, queued message and pause in typing (the draft is in the log).
    nonisolated private static let disk = DispatchQueue(label: "takes.chat.disk", qos: .utility)
    /// The newest log for each file not written yet. A burst of saves writes the last one once.
    nonisolated(unsafe) private static var due: [URL: (log: ChatLog, create: Bool)] = [:]
    nonisolated private static let dueLock = NSLock()

    /// Returns when every log saved so far is on disk. Before Takes quits, and before reading or
    /// removing chat files.
    nonisolated static func flushSaves() { disk.sync {} }

    /// `create`: make the folder if it is missing. Never for a session folder: a renamed session
    /// would come back as an empty copy under its old name (2026-10-01).
    private static func write(_ log: ChatLog, to url: URL, create: Bool) {
        let queued = dueLock.withLock { () -> Bool in
            defer { due[url] = (log, create) }
            return due[url] != nil
        }
        guard !queued else { return }
        disk.async {
            guard let next = dueLock.withLock({ due.removeValue(forKey: url) }) else { return }
            writeNow(next.log, to: url, create: next.create)
        }
    }

    nonisolated private static func writeNow(_ log: ChatLog, to url: URL, create: Bool) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        if create {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if let data = try? enc.encode(log) { try? data.write(to: url, options: .atomic) }
    }

    /// Claude (or Finder) renamed the session or moved it to another project: its folder took the
    /// chat file along. Find that folder by the conversation id and use it from now on.
    @discardableResult
    func follow() -> Bool {
        guard let old = session, old != lost, !FileManager.default.fileExists(atPath: old.path) else { return false }
        // Not found: the session went to the Trash. Search once, not on every session you open
        // (each search reads every chat log in the library; 2026-10-11).
        guard let found = Self.find(log.conversation, under: old.deletingLastPathComponent().deletingLastPathComponent()) else {
            lost = old
            return false
        }
        session = found
        file = Self.file(found)
        archive = found.appending(path: ".claude-chats")
        return true
    }

    /// The folder follow() searched for and did not find.
    @ObservationIgnored private var lost: URL?

    static func find(_ conversation: String, under root: URL) -> URL? {
        let fm = FileManager.default
        for project in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            for s in (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            where load(Self.file(s))?.conversation == conversation {
                return s.standardizedFileURL
            }
        }
        return nil
    }

    /// Where the CLI runs: the folder chosen in the menu, else your notes repo, else the session.
    static var folder: URL {
        let fm = FileManager.default
        if let saved = UserDefaults.standard.string(forKey: "claudeFolder"), fm.fileExists(atPath: saved) {
            return URL(fileURLWithPath: saved)
        }
        if Plugins.own {
            let life = fm.homeDirectoryForCurrentUser.appending(path: "Documents/Takes Notes")
            if fm.fileExists(atPath: life.path) { return life }
        }
        // The library, never the home folder: Claude looks through its folder, and in the home
        // folder macOS then asks for Downloads, Photos and Music (Jeremy's first launch, 2026-10-06).
        let root = UserDefaults.standard.string(forKey: "root").map { URL(fileURLWithPath: $0) }
            ?? fm.homeDirectoryForCurrentUser.appending(path: "Movies/Takes")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Every chat runs in the user's own Chrome next to the others (scouts, the poster, stats
    /// readers). 2026-10-03: agents opened a new tab for each post they read and left them open,
    /// so each one now gets exactly one tab, navigates it, and closes it at the end. The last tab
    /// stays (blank): closing it drops the tab group, and the next new tab then opens a window.
    /// A preview server in the foreground held a chat until its time limit; "Ship it" waited in
    /// the queue (2026-10-18).
    nonisolated static let endlessCommands = """
        A command that does not end on its own (a preview or dev server such as python3 -m \
        http.server or npm run dev, a watcher, tail -f) runs in the background (Claude Code: Bash \
        with run_in_background), never in the foreground: a foreground one holds this chat until \
        its time limit, and what the user sends meanwhile waits in the queue. Stop it when you \
        are done with it.
        """

    nonisolated static let browserRules = """
        Browser rules, always: only the Claude in Chrome tools. One tab is yours: call \
        tabs_create_mcp once, at your first browser step, write down the tabId it returns and pass \
        it on every browser call. To read the next page or post, navigate that same tab: never \
        open a second tab. Other chats work in the same Chrome: never pick a tab from \
        tabs_context_mcp, never use or close a tab you did not create. If a call says your tab is \
        gone, create one new tab and use only that one. Never activate or raise a window, never \
        switch the visible tab, never bring Chrome to the front, never use the system clipboard. \
        On a login wall, a CAPTCHA or a rate-limit message, stop and say so. When the task is \
        done, close your tab, unless tabs_context_mcp shows it is the last tab in the group: then \
        navigate it to about:blank and leave it open (an empty group makes the next new tab open \
        a window).
        """
    /// "bypassPermissions" (full access, like his terminal) or "acceptEdits".
    static var access: String { UserDefaults.standard.string(forKey: "claudeAccess") ?? "bypassPermissions" }

    /// Takes chats compact their conversation at this share of the context window, not near the end
    /// (2026-10-09: long chats grew slow and costly). Only Takes' own Claude processes get it: his
    /// terminal and other apps keep their own setting.
    nonisolated static let compactAt = 30

    /// The environment of a chat's Claude process: no variables from a Claude that started Takes,
    /// the login shell's PATH, and the early compaction.
    /// `board`: a chat without a session. Its jobs tell no session chat when they end (TAKES_BOARD).
    nonisolated static func environment(board: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k.hasPrefix("CLAUDECODE") || k.hasPrefix("CLAUDE_CODE_") { env[k] = nil }
        env["PATH"] = shellPath
        env["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] = String(compactAt)
        // The takes MCP loads its main tools at the start only for Takes' own chats (2026-10-10).
        env["TAKES_CHAT"] = "1"
        if let board { env["TAKES_BOARD"] = board } else { env["TAKES_BOARD"] = nil }
        // The installed MCP sits in Contents/Resources, so it cannot find the repo's gtm/ next to itself.
        if let r = Releaser.repo, FileManager.default.fileExists(atPath: r + "/gtm") { env["TAKES_GTM_DIR"] = r + "/gtm" }
        return env
    }

    /// Public view for a chat's takes server (2026-10-22): session chats and public boards (Styles,
    /// public plugins) get it; Performance, Comments and the admin plugin boards never do.
    nonisolated static func publicView(board: String?) -> Bool {
        guard PublicView.on else { return false }
        guard let board else { return true }
        return board == "styles" || Plugins.built.contains { $0.id == board && !Plugins.adminOnly($0) }
    }

    /// The library folder, as Library.init finds it.
    nonisolated static var libraryRoot: URL {
        UserDefaults.standard.string(forKey: "root").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies/Takes")
    }

    /// The takes MCP keeps the rules this chat has seen in this file (2026-10-10). Deleted when the
    /// rules may have left the conversation (a compaction, a run that ended early), so the next
    /// get_session shows them again.
    nonisolated static func rulesSeenFile(root: URL, conversation: String) -> URL {
        root.appending(path: "_library/.rules-seen/\(conversation).json")
    }

    nonisolated static func forgetRules(root: URL, conversation: String) {
        try? FileManager.default.removeItem(at: rulesSeenFile(root: root, conversation: conversation))
    }

    private func forgetRules() { Self.forgetRules(root: Self.libraryRoot, conversation: log.conversation) }

    /// The login shell's PATH, so Claude finds ffmpeg, python and the rest. Read once.
    nonisolated static let shellPath: String = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "printf %s \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(decoding: data, as: UTF8.self)
        return withLocalBin(s.isEmpty ? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" : s)
    }()

    /// Claude Code and the ffmpeg that Finish setup downloads live in ~/.local/bin (2026-10-05).
    nonisolated static func withLocalBin(_ path: String, bin: String = Setup.localBin) -> String {
        path.split(separator: ":").contains(Substring(bin)) ? path : path + ":" + bin
    }

    static let commentsAsk = "I left comments in Takes, some maybe on older versions. Read them with get_comments, "
        + "fix them in the newest version, and reply to each one (resolve=true when it is fixed)."

    /// Marks the open comments added after a typed message (2026-10-03): The user often means one
    /// of them, and Claude did not know they were there. Since 2026-10-04 every typed message in a
    /// session gets them, not only one with "@comments": he wrote about v19 and Claude never saw
    /// his open comment on v17. The chat shows the message without it.
    nonisolated static let commentsMark = "\n\n[@comments: open comments in Takes on this session"

    /// "@comments" typed in the box is taken out of the message: the comments go with every message.
    nonisolated static let commentsToken = "@comments"
    private nonisolated static let commentsTokenPattern = #"(?<!\S)@comments(?!\w)"#

    nonisolated static func mentionsComments(_ text: String) -> Bool {
        text.range(of: commentsTokenPattern, options: .regularExpression) != nil
    }

    /// The message without "@comments", as the chat shows it.
    nonisolated static func withoutCommentsToken(_ text: String) -> String {
        text.replacingOccurrences(of: commentsTokenPattern + #"[ \t]?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The message, then a short list of the open comments. Get_comments has the frames.
    nonisolated static func withComments(_ text: String, _ comments: [Comment]) -> String {
        let open = comments.filter(\.open)
        guard !open.isEmpty else { return text }
        let lines = open.prefix(20).map { c -> String in
            let where_ = c.shot.map { "shot \($0)" } ?? "\(c.file) @ \(c.timeLabel)"
            let said = c.text.count > 300 ? String(c.text.prefix(300)) + "…" : c.text
            return "- \(c.id) · \(where_) · \(said.replacingOccurrences(of: "\n", with: " "))"
        }
        let more = open.count > 20 ? "\n- and \(open.count - 20) more" : ""
        return text + commentsMark + ", some on older versions of a file. I may mean one of them; get_comments "
            + "has the frames and replies. When your work fixes one, reply_comment with resolve=true.]\n"
            + lines.joined(separator: "\n") + more
    }

    /// A message the user sent while Claude was working. The run stops, and the conversation goes
    /// on with this message (2026-10-02: he wants to steer a run he watches, not wait it out).
    private var steer: String?
    /// Claude is stopping to read a message the user sent while it worked.
    var steering: Bool { steer != nil }

    /// Messages the user sent while Claude worked, sent together when the run ends (2026-10-02:
    /// like the terminal, Return queues; ⌘Return steers). Saved with the log (2026-10-03).
    /// Files dragged or pasted in, sent with the next message (ChatAttach). Not saved.
    var attachments: [URL] = []
    var pendingImages = 0

    /// The message box's text, not sent yet. It lives here, not in the view, so a tab or session
    /// switch never loses it; it goes to disk 2 s after the last key, or at once with saveDraft().
    var draft = "" {
        didSet {
            guard draft != oldValue else { return }
            draftSave?.cancel()
            draftSave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { self?.saveDraft() }
            }
        }
    }
    @ObservationIgnored private var draftSave: Task<Void, Never>?

    func saveDraft() {
        draftSave?.cancel()
        draftSave = nil
        if log.draft != (draft.isEmpty ? nil : draft) { save() }
    }

    struct QueueItem: Identifiable, Equatable {
        let id = UUID()
        let text: String
        var fromHome = false
    }

    private(set) var queuedItems: [QueueItem] = [] {
        didSet {
            let pending = queuedItems.isEmpty ? nil : queued
            if log.pending != pending { log.pending = pending; save() }
        }
    }

    var queued: [String] {
        get { queuedItems.map(\.text) }
        set { queuedItems = newValue.map { QueueItem(text: $0) } }
    }

    @discardableResult
    func unqueue(at index: Int, matching id: UUID? = nil) -> Bool {
        guard queuedItems.indices.contains(index), id == nil || queuedItems[index].id == id else { return false }
        queuedItems.remove(at: index)
        return true
    }

    @discardableResult
    func unqueue(_ id: UUID) -> Bool {
        guard let index = queuedItems.firstIndex(where: { $0.id == id }) else { return false }
        return unqueue(at: index, matching: id)
    }

    /// Tests point this at a fake claude.
    nonisolated(unsafe) static var claudeOverride: String?

    /// Counts runs. A run's late callbacks (output, its end) are dropped once a newer run or a
    /// reset took over (2026-10-03).
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pipes: [Pipe] = []
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    /// When the watchdog first saw the process gone while the chat still said it runs.
    @ObservationIgnored private var deadSince: Date?
    /// The user pressed Stop: the run ends without going on to the queue.
    @ObservationIgnored private var stopped = false
    /// A fresh ask (send's `fresh`) waits in the queue: the run that sends the queue starts a new
    /// conversation. A steer or a go-on after a drop never uses it: they continue the cut-off run (2026-11-05).
    @ObservationIgnored private var freshNext = false

    /// Keeps the Mac from sleeping by itself while Claude works. Closing the lid still sleeps it.
    @ObservationIgnored private var awake: NSObjectProtocol?
    /// A run that lost its connection (the lid closed, the Wi-Fi dropped) goes on by itself once
    /// the Mac is online again (2026-10-03). At most 3 times in a row, then the user decides.
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var resumes = 0
    /// Waiting to go on after a lost connection.
    private(set) var reconnecting = false
    static let goOnDropped = "The connection dropped while you worked (the Mac slept or went offline). Go on where you stopped. Check what you already did before you repeat a step: a subagent that was cut off can be started again."

    /// An error that a lost connection or a busy server causes, not one a retry cannot fix.
    nonisolated static func isConnectionError(_ text: String) -> Bool {
        let t = text.lowercased()
        let never = ["rate limit", "usage limit", "credit", "401", "403", "login", "authenticat", "invalid api key", "prompt is too long"]
        if never.contains(where: t.contains) { return false }
        let drops = ["connection", "network", "econnreset", "econnrefused", "etimedout", "enotfound", "eai_again",
                     "fetch failed", "socket", "timed out", "timeout", "offline", "overloaded", "api error: 5", "529", "503", "502"]
        return drops.contains(where: t.contains)
    }
    /// Claude is compacting: a steer would kill it, so every message queues.
    var compacting: Bool { running && lastAsk.map { Self.isCompact($0.text) } == true }

    nonisolated static func isCompact(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "/compact" || t.hasPrefix("/compact ") || t.hasPrefix("/compact\n")
    }

    /// Notes about jobs that ended while the chat could not hear them (JobBoard.takeHeld): they go
    /// in front of the user's next message. Set by AppModel.
    static var heldNotes: (@MainActor (URL) -> (text: String, lines: [ChatMessage])?)?
    /// This chat's own source of held notes, before `heldNotes`. Tests: every AppModel a test makes
    /// sets the shared one, and a job test lost its notes to one made beside it (2026-10-27).
    @ObservationIgnored var notesFrom: (@MainActor (URL) -> (text: String, lines: [ChatMessage])?)?

    /// The user pressed Stop, and nothing ran since: a job's end waits for his next message.
    var stoppedByYou: Bool { stopped }

    /// Display earlier Home turns only in an empty thread. Send just once, with the transcript as background.
    /// `origin`: from the phone's Home (Phone.origin).
    func sendFromHome(_ message: String, title: String, shown: String?, history: HomeConversation?, origin: String? = nil) {
        if let history, !running, messages.isEmpty {
            messages = history.messages
        }
        if !running, exePath == nil, let shown { append(ChatMessage(role: .user, text: shown)) }
        send(message, title: title, onStage: nil, origin: origin, shown: shown, fromHome: true)
    }

    /// `now`: stop the run and go on with this message (steer). Otherwise it waits its turn.
    /// `origin`: where on his phone the user sent it from (Phone.origin); nil from the Mac.
    /// `shown`: what the panel shows for a button's ask; Claude gets `text`, the instructions.
    /// `notes`: a job ended (JobBoard): the panel shows these tick lines instead of a message from the user.
    /// `fresh`: a board's own run (the Site climb) starts a new conversation that gets a recap of the
    /// panel. One long conversation carried 150k+ tokens into every run (2026-11-05).
    func send(_ text: String, title: String, onStage: URL?, now: Bool = false, origin: String? = nil, shown: String? = nil,
              notes: [ChatMessage] = [], fresh: Bool = false, fromHome: Bool = false) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let shown = shown ?? text
        sent += 1
        // The newest message decides: a steer or queued message from the Mac clears the phone's note.
        self.origin = origin
        if text != Self.goOnDropped { cancelResume(); resumes = 0 }
        // A run whose process is gone cannot take a message: settle it first (2026-10-03: a steer
        // into a dead run waited forever, and the chat said "working" for good).
        heal(force: true)
        // /compact must be the whole message: as a steer it would become "I interrupted you.
        // /compact", which Claude reads as text and nothing compacts (2026-10-03).
        if running && (!now || compacting || Self.isCompact(text)) {
            queuedItems.append(QueueItem(text: text, fromHome: fromHome))
            if fresh { freshNext = true }
            return
        }
        // Jobs that ended while the chat was stopped or could not hear: their notes go first, as
        // their own lines. /compact must stay alone.
        if notes.isEmpty, let session, !Self.isCompact(text), let held = (notesFrom ?? Self.heldNotes)?(session) {
            held.lines.forEach(append)
            text = held.text + "\n\n" + text
        }
        if running {
            append(ChatMessage(role: .user, text: shown))
            steer = (steer ?? "I interrupted you.") + "\n" + text
            end(process)
            return
        }
        guard let claude = exePath else {
            append(ChatMessage(role: .error, text: Agents.installed.isEmpty
                ? "The chat is not set up yet. Click Finish setup in the sidebar, then try again."
                : "\(agent.name) is not on this Mac. Pick another agent in the line under Takes, or install \(agent.name) and try again."))
            return
        }
        if Self.isCompact(text) && !agent.adapter.compacts {
            append(ChatMessage(role: .error, text: "\(agent.name) compacts the conversation by itself."))
            return
        }
        if Self.isCompact(text) && !log.started {
            append(ChatMessage(role: .error, text: "Nothing to compact yet."))
            return
        }
        if notes.isEmpty { append(ChatMessage(role: .user, text: shown)) } else { notes.forEach(append) }
        run(text, claude: claude, title: title, onStage: onStage, fresh: fresh, fromHome: fromHome)
    }

    /// Claude Code deletes old conversations (after 30 days by default), and one made in another
    /// folder cannot be resumed here. Then start a new one and hand it what the panel shows.
    private var lastAsk: (text: String, title: String, onStage: URL?, recovered: Bool, actions: [String]?)?
    /// Where the newest message came from when the user sent it from his phone, told to Claude with
    /// each run: else it takes him to be at this panel and misreads "this" (2026-10-03).
    private var origin: String?

    /// `fresh`: start a new conversation with a recap. A rejected launch can recover just once.
    private func run(_ text: String, claude: String, title: String, onStage: URL?, fresh: Bool = false,
                     fromHome: Bool = false, recovered: Bool = false) {
        var note: String?
        follow()
        // A failed launch can reserve the ID before the first init event (2026-12-22).
        if fresh, !Self.isCompact(text) {
            // The log stays (pending, draft, actions, agent, messages): only the conversation is new.
            let old = log.conversation
            log.conversation = UUID().uuidString.lowercased()
            log.started = false
            log.thread = nil
            log.context = nil
            context = nil
            Self.forgetRules(root: Self.libraryRoot, conversation: old)
            let prior = messages.lastIndex { $0.role == .user || $0.isJobNote } ?? messages.endIndex
            let recap = Self.recap(messages[..<prior])
            if !recap.isEmpty { note = "This is a new conversation for this run. The panel showed before it:\n" + recap }
        }
        lastAsk = (text, title, onStage, recovered, log.actions)
        unread = false
        stopped = false
        deadSince = nil
        generation += 1
        let gen = generation
        running = true
        clock = TurnClock(agent: agent.rawValue)
        if awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Takes is working")
        }
        parser = ChatParser(messages, context: context, adapter: agent.adapter)
        homeRequest = fromHome
        if fromHome || boardName == "start" { parser?.nimo = NimoSignals() }
        stderr = Data()

        let agent = self.agent
        // What changes from message to message. Claude Code gets it in front of the message, so its
        // instructions stay the same: its process can stay open (ChatWarm) and the prompt cache holds.
        var notes: [String] = []
        var context: String
        if let session {
            let id = Store.sessionID(session).map { ", session id \($0)" } ?? ""
            context = """
            The user is talking to you from the chat panel inside the Takes app. This conversation \
            belongs to one Takes session: "\(title)", folder \(session.path)\(id). "This video" and \
            "this session" mean that folder. If the folder gets a new name, the id still finds it. \
            Use the takes MCP tools and the video skills as you \
            would from the terminal. The user reads your replies in a narrow panel: keep them short, \
            no tables, no headings. The user often works in another session while you run: show a \
            finished result only with open_in_app, and never open files or apps on the user's screen \
            (hyperframes preview needs --no-open). When you show thumbnails, \
            put each image path on its own line: its card has a "Use as cover" button. If \
            posts/linkedin.md has a cover: field, put that image in the recipe's cover \
            (render_edit) so every new version starts with it. Build each edit version with \
            render_edit and save it with publish_edit. When the user \
            brainstorms a video idea or asks for a storyboard, use the takes-storyboard skill: script \
            first, then set_storyboard (it shows on the Storyboard tab). get_session and next_path \
            give the rules for the step (from past comments) the first time; follow each one; \
            render_edit checks each version it makes, and check_edit checks any other new edit \
            before you show it; resolve each comment with a lesson.
            """
            if Features.blog {
                context += " A blog post or article is posts/article.md (set_post platform=article: markdown with " +
                    "the blog's components, shown as your blog shows it); the LinkedIn and X articles and the video come from it."
            }
            if let onStage {
                notes.append("Right now the user has \(CommentStore.path(of: onStage, in: session)) open in the player.")
            } else if UserDefaults.standard.string(forKey: "rightTab") == "post",
                      let side = Plugins.postSide(UserDefaults.standard.string(forKey: "postPlatform") ?? "") {
                notes.append(side.context(session))
            } else if UserDefaults.standard.string(forKey: "rightTab") == "post",
                      case let p = PostPlatform.stored(UserDefaults.standard.string(forKey: "postPlatform") ?? "") {
                // Which post he looks at, so "make it shorter" lands on the right one (2026-10-04).
                notes.append("Right now the user has the Post tab open on the \(p.name) side (\(p.rel)).")
                if let c = CarouselFile.read(session)?.context(p) { notes.append(c) }
            }
        } else if boardName.hasPrefix("comments") {
            context = CopilotAsk.context
        } else if let plugin = Self.boardContexts[boardName] {
            context = plugin()
        } else if let f = Self.family(boardName), let family = Plugins.builtChatPlugin(f.name)?.chatFamily {
            context = family(f.key)
        } else if let plugin = Plugins.builtChatPlugin(boardName)?.chatContext {
            // The build's list (2026-10-22): in Public view a hidden board's chat still gets its own context.
            context = plugin()
        } else if boardName == "styles" {
            context = """
            The user is talking to you from the Styles board inside the Takes app. It shows the named \
            styles (~/Movies/Takes/_library/styles/) side by side: each style's preview.mp4, its \
            guide, tokens and parts, with your notes. Use the takes MCP tools: library action=get, \
            library action=create_style, library action=save, get_comments and reply_comment with library \
            'style:<Name>'. A change to a part is a new version, never an overwrite. The user often works \
            elsewhere while you run: never open files or apps on the user's screen \
            (hyperframes preview needs --no-open). The user reads your replies in a narrow panel: keep them short, no tables, no headings.
            """
        } else {
            context = """
            The user is talking to you from the Performance board inside the Takes app. The board \
            shows the LinkedIn and X numbers from ~/Movies/Takes/_library/social.json and \
            redraws by itself when that file changes. To update it, follow the "Social data" \
            runbook in your notes repo tracking/README.md: run python3 tracking/scripts/refresh_social.py \
            from your notes repo, and when a source is OLD get the export from the user's \
            signed-in Chrome. Each NEED line is a post still missing numbers: read it on its page \
            as the runbook says, one post after the other in your one tab. Done means no OLD and \
            no NEED line. The user reads your replies in \
            a narrow panel: keep them short, no tables, no headings.
            """
        }
        if agent.adapter.browser, !boardName.hasPrefix("comments") || session != nil { context += "\n\n" + Self.browserRules }
        context += "\n\n" + ChatRefs.howTo
        context += "\n\n" + Self.endlessCommands
        if !PublicView.on, let note = Releaser.agentNote { context += "\n\n" + note }
        for note in Plugins.agentNotes { context += "\n\n" + note }
        if let origin { notes.append(origin) }
        if let note { notes.append(note) }
        // A note stays in the conversation: when the user closed what it named, say so once.
        if agent == .claude, session != nil, !Self.isCompact(text) {
            let looks = onStage != nil || UserDefaults.standard.string(forKey: "rightTab") == "post"
            if !looks, lookNoted != false, log.started {
                notes.insert("The user has no file open in the player and the Post tab closed now: earlier notes on what is open are out of date.", at: 0)
            }
            lookNoted = looks
        }
        if !Self.isCompact(text), let done = takeActions() { notes.append(done) }
        var ask = text
        if !notes.isEmpty {
            if agent == .claude {
                if !Self.isCompact(text) { ask = "[Takes note: " + notes.joined(separator: "\n\n") + "]\n\n" + text }
            } else {
                context += "\n\n" + notes.joined(separator: "\n\n")
            }
        }

        if !log.started { log.agent = agent.rawValue }
        let canWarm = agent == .claude && Warm.on && !Self.isCompact(text) && (Self.claudeOverride.map { $0.hasSuffix("/claude-warm") } ?? true)
        let board = session == nil ? boardName : nil
        let family = board.flatMap { Self.family($0) }
        let modelPicker = family.flatMap { Plugins.builtChatPlugin($0.name)?.chatModel }
        let picked = family.flatMap { modelPicker?($0.key) }
        var turn = ChatTurn(
            context: context, model: Self.turnModel(agent, picked: picked), conversation: log.conversation, thread: log.thread,
            started: log.started, access: Self.access, board: board, warm: canWarm)
        turn.resolveDefaultModel = modelPicker != nil
        // Public view (2026-10-22): the takes server hides the admin tools and text. Admin boards keep
        // them, so their jobs run on. A flip changes the warm key, so it applies at the next message.
        turn.publicView = Self.publicView(board: board)
        let start = ChatStart(exe: claude, adapter: agent.adapter, mcp: agent == .claude, turn: turn, folder: Self.folder,
                              canWarm: canWarm, ask: ask)
        starting = gen
        early = Early()
        launch(start, gen: gen, reuse: canWarm ? warm : nil)
    }

    // MARK: Starting the process

    /// The run `gen` is being set up off the main thread: its MCP file, environment and process.
    /// Until it is, the run has no process, and nothing may settle it as dead (heal).
    @ObservationIgnored private var starting: Int?
    /// What the process said, or its end, before its start reached the main thread: handled once
    /// the run has its process, in order.
    @ObservationIgnored private var early = Early()
    /// One handoff per launch. A stopped launch cannot claim the next turn's process.
    @ObservationIgnored private var spawned: Spawned?
    /// Main-thread time spent attaching started processes, for ChatStartBench.
    @ObservationIgnored private(set) var startMainMs = 0.0

    struct Early {
        var lines: [String] = []
        var end: (rest: [String], status: Int32, killed: Bool)?
    }

    final class Spawned: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        var pending: Bool { lock.withLock { !cancelled } }

        func accept(_ p: Process) -> Bool {
            lock.withLock {
                guard !cancelled else { return false }
                process = p
                return true
            }
        }

        func cancel() -> Process? {
            lock.withLock { cancelled = true; return process }
        }
    }

    /// One run's start, as the main thread hands it off.
    struct ChatStart: @unchecked Sendable {
        let exe: String
        let adapter: any ChatAdapter
        /// Claude Code: it loads only the user's MCP servers (ChatMCP).
        let mcp: Bool
        var turn: ChatTurn
        let folder: URL
        let canWarm: Bool
        let ask: String
    }

    /// What the start worked out off the main thread.
    struct Ready: @unchecked Sendable {
        let args: [String]
        let env: [String: String]
        let key: String
        var error: Error? = nil
    }

    enum Started: @unchecked Sendable {
        /// The open process has the same key: it takes the message.
        case reuse
        case new(Process, input: FileHandle, output: Pipe, errors: Pipe, lines: StreamLines)
        case failed(Error)
    }

    /// Runs the start's file and process work in order, off the main thread (2026-11-07). On the
    /// main thread it read ~/.claude.json and wrote the MCP file, ran a login shell for PATH (first
    /// message), read the warm key's files and started the process: 4-13 ms each message, 50-100 ms
    /// the first time, and a 1.7 s hang when a file open stalled (a phone message, 2026-10-24).
    nonisolated private static let starter = DispatchQueue(label: "takes.chat.start", qos: .userInitiated)

    private func launch(_ s: ChatStart, gen: Int, reuse: WarmClaude?) {
        let reuseKey = reuse.flatMap { $0.process.isRunning ? $0.key : nil }
        let launch = Spawned()
        spawned = launch
        Self.starter.async { [weak self] in
            Self.startProbe?(Thread.isMainThread)
            guard launch.pending else { return }
            let ready = Self.prepare(s)
            guard launch.pending else { return }
            if let reuseKey, ready.key == reuseKey {
                DispatchQueue.main.async { self?.started(gen, s, ready, .reuse) }
                return
            }
            let result = Self.spawn(s, ready, gen: gen, chat: self, launch: launch)
            DispatchQueue.main.async { self?.started(gen, s, ready, result) }
        }
    }

    /// Tests: called on the thread that sets a run up.
    nonisolated(unsafe) static var startProbe: (@Sendable (Bool) -> Void)?

    nonisolated static func prepare(_ s: ChatStart) -> Ready {
        var turn = s.turn
        if turn.resolveDefaultModel {
            do { turn.model = try s.adapter.resolveModel(turn.model, folder: s.folder) }
            catch { return Ready(args: [], env: [:], key: "", error: error) }
        }
        turn.mcpConfig = s.mcp ? ChatMCP.config(folder: s.folder) : nil
        var env = environment(board: turn.board)
        // The takes server knows the chat by it (rules seen, jobs). Claude Code sets its own
        // CLAUDE_CODE_SESSION_ID, the same id; pi hands its environment to its MCP servers.
        env["TAKES_CHAT_ID"] = turn.conversation
        env["TAKES_AGENT"] = s.adapter.kind.rawValue
        env["TAKES_MODEL"] = turn.model
        env[PublicView.envKey] = turn.publicView ? "1" : nil
        let args = s.adapter.chatArguments(turn)
        turn.started = true  // the key leaves out how the process found the conversation
        let key = s.canWarm ? Warm.key(exe: s.exe, args: s.adapter.chatArguments(turn), env: env, mcp: turn.mcpConfig, folder: s.folder) : ""
        return Ready(args: args, env: env, key: key)
    }

    nonisolated private static func spawn(_ s: ChatStart, _ r: Ready, gen: Int, chat: ClaudeChat?, launch: Spawned) -> Started {
        if let error = r.error { return .failed(error) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: s.exe)
        p.arguments = r.args
        p.currentDirectoryURL = s.folder
        p.environment = r.env
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = errors
        // Lines are cut and big tool results shrunk here, on the pipe's thread; the main thread
        // only parses what the chat shows (2026-10-03).
        let lines = StreamLines()
        handlers(p, output: output, errors: errors, lines: lines, gen: gen, chat: chat)
        do { try p.run() } catch { return .failed(error) }
        // Make Stop possible even if writing a long prompt blocks. If Stop won the race,
        // close the pipe without ever giving the agent the cancelled request.
        guard launch.accept(p) else {
            try? input.fileHandleForWriting.close()
            AgentCommands.stopAgent(p)
            return .failed(CancellationError())
        }
        if s.canWarm {
            // A failed write: the process is gone, and its end settles the run.
            _ = Warm.write(Warm.line(s.ask), to: input.fileHandleForWriting)
        } else {
            // Without SIGPIPE: a process that ended at once must not end Takes (its end settles the run).
            _ = Warm.write(Data(s.ask.utf8), to: input.fileHandleForWriting)
            try? input.fileHandleForWriting.close()
        }
        return .new(p, input: input.fileHandleForWriting, output: output, errors: errors, lines: lines)
    }

    /// The start is ready: the run gets its process, on the main thread.
    private func started(_ gen: Int, _ s: ChatStart, _ r: Ready, _ result: Started) {
        let t0 = CACurrentMediaTime()
        defer { startMainMs += (CACurrentMediaTime() - t0) * 1000 }
        guard generation == gen, starting == gen, running else {
            // A reset or a quit came first: the new process is not this chat's any more.
            if case .new(let p, let input, let output, let errors, _) = result {
                p.terminationHandler = nil
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                try? input.close()
                end(p)
            }
            return
        }
        starting = nil
        spawned = nil
        switch result {
        case .reuse:
            // The open process takes the message. If it went away meanwhile, a new one starts.
            if let w = warm, w.key == r.key, w.process.isRunning {
                WarmPool.leave(self)
                warm?.timer?.cancel()
                warm?.timer = nil
                listen(w.process, output: w.output, errors: w.errors, lines: w.lines, gen: gen)
                if Warm.write(Warm.line(s.ask), to: w.input) {
                    clock?.process = "open"
                    process = w.process
                    pipes = [w.output, w.errors]
                    watch(gen)
                    afterStart()
                    return
                }
            }
            dropWarm()
            starting = gen
            launch(s, gen: gen, reuse: nil)
        case .failed(let error):
            dropWarm()
            running = false
            letSleep()
            append(ChatMessage(role: .error, text: "Couldn't start the chat: \(error.localizedDescription)"))
        case .new(let p, let input, let output, let errors, let lines):
            dropWarm()
            self.lines = lines
            process = p
            pipes = [output, errors]
            if s.canWarm {
                clock?.process = "new"
                warm = WarmClaude(process: p, input: input, output: output, errors: errors, lines: lines, key: r.key)
            }
            watch(gen)
            afterStart()
        }
    }

    /// What came while the process started, then a stop or a steer sent meanwhile: as if each came
    /// just after the start.
    private func afterStart() {
        let e = early
        early = Early()
        if !e.lines.isEmpty { take(e.lines) }
        if let end = e.end {
            if let p = process, warm?.process === p { forgetWarm() }
            if !end.rest.isEmpty { take(end.rest) }
            finish(status: end.status, killed: end.killed)
            return
        }
        if running, stopped || steer != nil { end(process) }
    }

    /// Takes the process's output and its end for the run `gen`.
    private func listen(_ p: Process, output: Pipe, errors: Pipe, lines: StreamLines, gen: Int) {
        self.lines = lines
        Self.handlers(p, output: output, errors: errors, lines: lines, gen: gen, chat: self)
    }

    nonisolated private static func handlers(_ p: Process, output: Pipe, errors: Pipe, lines: StreamLines, gen: Int, chat: ClaudeChat?) {
        output.fileHandleForReading.readabilityHandler = { [weak chat] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            let got = lines.feed(d)
            guard !got.isEmpty else { return }
            DispatchQueue.main.async {
                guard let chat, chat.generation == gen else { return }
                if chat.starting == gen { chat.early.lines += got } else { chat.take(got) }
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak chat] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            DispatchQueue.main.async { if chat?.generation == gen { chat?.stderr.append(d) } }
        }
        p.terminationHandler = { [weak chat] proc in
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            // What is left, without waiting for the end of the pipe: a tool's child that outlives
            // Claude keeps the pipe open, and waiting for it kept the chat "working" (2026-10-03).
            let rest = lines.feed(Self.drain(output.fileHandleForReading))
            let status = proc.terminationStatus, reason = proc.terminationReason
            DispatchQueue.main.async {
                guard let chat else { return }
                if chat.warm?.process === proc { chat.forgetWarm() }
                guard chat.generation == gen else { return }
                if chat.starting == gen {
                    chat.early.end = (rest, status, reason == .uncaughtSignal)
                    return
                }
                if !rest.isEmpty { chat.take(rest) }
                chat.finish(status: status, killed: reason == .uncaughtSignal)
            }
        }
    }

    /// Checks every 2 s that the process still lives; one that is gone settles the chat.
    private func watch(_ gen: Int) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.generation == gen, self.running else { return }
                self.heal()
            }
        }
    }

    func stop() {
        celebration.clear()
        steer = nil; queued = []; cancelResume(); stopped = true; freshNext = false
        // A slow file or model lookup must not keep Stop waiting or send the ask later.
        if starting != nil {
            dropWarm()
            end(detach())
            finish(status: SIGTERM, killed: true)
            return
        }
        end(process)
        heal(force: true)
    }

    /// Stop from the phone: the messages that waited go back into its box, as the Mac's Stop does with its own.
    func stopKeepingQueue() -> [String] {
        let waiting = queued.map(CopilotAsk.shown)
        stop()
        return waiting
    }

    /// Stop the CLI and the exact process tree it started. Children may hold our pipes or ignore
    /// TERM, so keep their start identities and escalate quickly without touching other agents.
    private func end(_ p: Process?) {
        guard let p, p.isRunning else { return }
        if warm?.process === p { forgetWarm() }
        AgentCommands.stopAgent(p)
    }

    /// Reads what a pipe holds now and stops at the first empty read, never waiting for its end.
    nonisolated static func drain(_ h: FileHandle) -> Data {
        let fd = h.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 { out.append(contentsOf: buf[0..<n]) } else if n < 0 && errno == EINTR { continue } else { break }
        }
        return out
    }

    /// The chat says it runs but its process is gone and its end never came (2026-10-03: a chat
    /// showed "Claude quit (code 15)." and "Claude is working" for good). Settles it as an end.
    /// The watchdog waits 2 s for the normal end first; `force` (a new message, the phone asking)
    /// does not wait.
    @discardableResult
    func heal(force: Bool = false) -> Bool {
        guard running else { deadSince = nil; return false }
        if let p = process, p.isRunning { deadSince = nil; return false }
        // Its process is being started: not dead.
        if starting != nil { deadSince = nil; return false }
        if !force {
            guard let since = deadSince else { deadSince = Date(); return false }
            guard -since.timeIntervalSinceNow >= 2 else { return false }
        }
        let p = process
        p?.terminationHandler = nil
        pipes.forEach { $0.fileHandleForReading.readabilityHandler = nil }
        // An end already on its way to the main queue must not finish a second time.
        generation += 1
        if let out = pipes.first {
            let rest = Self.drain(out.fileHandleForReading)
            if !rest.isEmpty, let lines { take(lines.feed(rest)) }
        }
        let gone = p.map { !$0.isRunning } ?? true
        finish(status: gone ? p?.terminationStatus ?? -1 : -1,
               killed: gone && p?.terminationReason == .uncaughtSignal)
        return true
    }

    /// Lets go of the running process: its output and its end no longer reach this chat.
    private func detach() -> Process? {
        let p = process ?? spawned?.cancel()
        spawned = nil
        process = nil
        if let p, warm?.process === p { forgetWarm() }
        p?.terminationHandler = nil
        pipes.forEach { $0.fileHandleForReading.readabilityHandler = nil }
        pipes = []
        watchdog?.cancel()
        watchdog = nil
        generation += 1
        starting = nil
        early = Early()
        return p
    }

    private func letSleep() {
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
    }

    private func cancelResume() {
        resumeTask?.cancel()
        resumeTask = nil
        reconnecting = false
    }

    /// Waits until the Mac is online, then sends the go-on message into the same conversation.
    private func resumeWhenOnline(title: String, onStage: URL?) {
        resumes += 1
        reconnecting = true
        let wait = [10, 30, 60][min(resumes, 3) - 1]
        resumeTask = Task { [weak self] in
            await Online.wait()
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, !self.running, let claude = self.exePath else { return }
            self.reconnecting = false
            self.resumeTask = nil
            self.append(ChatMessage(role: .user, text: Self.goOnDropped))
            self.run(Self.goOnDropped, claude: claude, title: title, onStage: onStage)
        }
    }

    /// The app quits: the terminationHandler will not get to run, so save now. The CLI keeps what
    /// it did so far, and the next message resumes the conversation from there.
    func quit() {
        saveDraft()
        // A run still starting: its process, if the start made one by now. A start stuck on a file
        // does not hold the quit for long. Detaching cancels a launch that has not written its ask.
        let pending = starting != nil
        if pending {
            let done = DispatchSemaphore(value: 0)
            Self.starter.async { done.signal() }
            _ = done.wait(timeout: .now() + 2)
            dropWarm()
        }
        if !running { dropWarm() }
        guard running else { return }
        let process = detach()
        guard process != nil || pending else { return }
        // A steer that did not go out yet waits in the queue, which is saved: it goes next launch.
        if let steer { queuedItems.append(QueueItem(text: steer.replacingOccurrences(of: "I interrupted you.\n", with: ""))) }
        steer = nil
        process?.terminate()
        if var parser {
            parser.closeOpen()
            if parser.started { log.started = true }
            if let t = parser.thread { log.thread = t }
            messages = parser.messages
        }
        parser = nil
        running = false
        letSleep()
        cancelResume()
        messages.append(ChatMessage(role: .error, text: Self.cutOff))
        // It goes on by itself at the next launch (2026-10-10: an update quit Takes under two
        // chats, and the user found his asks undone hours later). ChatHub.resume opens this chat.
        queuedItems.insert(QueueItem(text: Self.goOn), at: 0)
        save()
    }

    static let cutOff = "Takes quit while the chat was working."
    static let goOn = "Takes quit while you were working. Go on where you stopped."
    /// The last reply was cut off by a quit.
    /// Stored, like `mood`: the message box shows it, and a computed one made the box redraw for
    /// each new message, also every board action line (2026-11-06).
    private(set) var wasCutOff = false

    /// A new conversation. The old one goes to the history (and stays in Claude Code's).
    func reset() {
        celebration.clear()
        // The old run must not finish into the new conversation (2026-10-03: the phone's "Run now"
        // resets and sends at once; the old run's end then put the old messages back and dropped
        // the new ask from the queue).
        steer = nil; queued = []; cancelResume()
        let pending = starting != nil
        let p = detach()
        if p != nil || pending {
            end(p)
            if var parser {
                parser.closeOpen()
                if parser.started { log.started = true }
                messages = parser.messages
            }
            parser = nil
            running = false
            letSleep()
        }
        dropWarm()
        shelve()
        log = ChatLog(conversation: UUID().uuidString.lowercased())
        messages = []
        context = nil
        agentTick += 1
        save()
    }

    /// Past conversations, newest first.
    func past() -> [PastChat] {
        Self.flushSaves()  // shelve() may still be writing the newest one
        let files = (try? FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url -> PastChat? in
            guard let log = Self.load(url), !log.messages.isEmpty else { return nil }
            let first = log.messages.first { $0.role == .user }?.text ?? "Conversation"
            let line = first.split(separator: "\n").first.map(String.init) ?? first
            return PastChat(file: url, title: line, date: log.updated, count: log.messages.filter { $0.role == .user }.count)
        }
        .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Opens a past conversation. The open one goes to the history first.
    func resume(_ past: PastChat) {
        guard !running, let saved = Self.load(past.file) else { return }
        shelve()
        Self.flushSaves()
        try? FileManager.default.removeItem(at: past.file)
        log = saved
        messages = saved.messages
        context = saved.context
        unread = false
        agentTick += 1
        save()
    }

    func forget(_ past: PastChat) {
        Self.flushSaves()
        try? FileManager.default.removeItem(at: past.file)
    }

    /// Keeps the open conversation in the history, if it has anything in it.
    private func shelve() {
        guard !messages.isEmpty else { return }
        log.messages = messages
        log.context = context
        if session != nil { follow() }
        Self.write(log, to: archive.appending(path: "\(log.conversation).json"), create: true)
    }

    private func take(_ lines: [String]) {
        // Output from an open process between runs: it did something by itself. Its next run could
        // mix that up with the answer, so it ends; the next message starts a new process.
        guard parser != nil else {
            if warm != nil, lines.contains(where: { !$0.isEmpty }) { dropWarm() }
            return
        }
        for line in lines { parser?.consume(line) }
        if let wins = parser?.nimo?.wins, !wins.isEmpty {
            parser?.nimo?.wins.removeAll()
            if !stopped && steer == nil { celebration.show(wins) }
        }
        clock?.saw(lines)
        if parser?.compacted == true {
            forgetRules()
            parser?.compacted = false
        }
        if parser?.started == true && !log.started { log.started = true }
        if let t = parser?.thread, log.thread != t { log.thread = t }
        publish()
        // An open process stays alive after its answer: the answer's end is the run's end. Not while
        // background tasks run: Claude Code answers again when they end (2026-10-18: the comment
        // scout's 4 agents died at its first answer, 4 runs in a row).
        guard running, let w = warm, w.process === process, parser?.finished == true else { return }
        if lines.contains(where: { $0.contains(#""type":"result""#) && $0.contains(#""is_error":true"#) }) {
            // A failed turn (API error, lost login, rate limit): it is not kept. The end of its
            // input ends it, and its exit and stderr settle the run as before.
            forgetWarm()
            try? w.input.close()
            return
        }
        if parser?.settled == true {
            park()
            finish(status: 0, killed: false)
        } else if parser?.background == 0 {
            // The tasks ended but no turn came yet. One normally starts at once; if none comes in
            // Warm.quiet, the run ends as it is.
            let gen = generation
            quietEnd?.cancel()
            quietEnd = Task { [weak self] in
                try? await Task.sleep(for: Warm.quiet)
                guard !Task.isCancelled, let self, self.generation == gen, self.running,
                      self.parser?.finished == true, self.parser?.background == 0 else { return }
                self.park()
                self.finish(status: 0, killed: false)
            }
        }
    }

    /// The open process waits for the next message, at most Warm.idle.
    private func park() {
        warm?.timer?.cancel()
        warm?.timer = Task { [weak self] in
            try? await Task.sleep(for: Warm.idle)
            guard !Task.isCancelled, let self, !self.running else { return }
            self.dropWarm()
        }
        WarmPool.park(self)
    }

    /// Ends the open process, if there is one, and lets go of it first: its end reaches no run.
    func dropWarm() {
        guard let w = warm else { return }
        forgetWarm()
        if process === w.process { return end(w.process) }  // a run uses it: its end settles the run
        w.process.terminationHandler = nil
        w.output.fileHandleForReading.readabilityHandler = nil
        w.errors.fileHandleForReading.readabilityHandler = nil
        try? w.input.close()  // Claude Code ends at the end of its input
        end(w.process)
    }

    /// The process is no longer kept open (it ended, or a run ends it).
    private func forgetWarm() {
        warm?.timer?.cancel()
        warm = nil
        WarmPool.leave(self)
    }

    /// The agent's process while it is open, so the panel can show the commands it runs.
    var messagePlaceholder: String {
        if compacting { return "Queue a message: it goes after compacting" }
        return running ? "Queue a message (⌘Return: Takes stops and reads it now)" : "Message Takes"
    }

    var agentPID: pid_t? { agentRun?.pid }

    struct AgentRun: Equatable, Sendable {
        let pid: pid_t
        let process: ObjectIdentifier
    }

    var agentRun: AgentRun? {
        guard let p = process ?? warm?.process, p.isRunning else { return nil }
        return AgentRun(pid: p.processIdentifier, process: ObjectIdentifier(p))
    }

    /// Only poll running shell commands while a turn is active or rows are already shown, so a
    /// parked warm process does not poll /bin/ps every 2 s while idle (2026-12-11).
    func commandPollRun(showingRows: Bool) -> AgentRun? {
        guard running || showingRows else { return nil }
        return agentRun
    }

    /// The open process's id, for tests.
    var warmPID: pid_t? { warm.map { $0.process.processIdentifier } }

    // A reply streams in a few words per line. Showing each one made the panel regroup and compare
    // every message per word, in each chat that streams. Show the parser's state at most 10 times
    // a second instead (2026-10-01). finish() shows the final state at once.
    /// The current process's line cutter (the watchdog drains through it too).
    @ObservationIgnored private var lines: StreamLines?
    @ObservationIgnored private var lastShown = Date.distantPast
    @ObservationIgnored private var showDue = false

    private func publish() {
        let wait = 0.1 - Date().timeIntervalSince(lastShown)
        guard wait <= 0 else {
            if !showDue {
                showDue = true
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    self?.showDue = false
                    self?.publish()
                }
            }
            return
        }
        guard let parser else { return }
        lastShown = Date()
        if parser.messages != messages { messages = parser.messages }
        if parser.context != context { context = parser.context }
    }

    private func finish(status: Int32, killed: Bool) {
        guard running else { return }
        quietEnd?.cancel()
        watchdog?.cancel()
        watchdog = nil
        deadSince = nil
        pipes = []
        var parser = self.parser ?? ChatParser(messages, context: context, adapter: agent.adapter)
        Usage.addTokens(parser.spent, out: parser.spentOut)
        let why = String(decoding: stderr, as: UTF8.self)
        let rejected = log.started ? agent.adapter.lost(why)
            : !parser.receivedEvent && status != 0 && agent.adapter.occupied(why, conversation: log.conversation)
        if rejected, !killed, !stopped, steer == nil, !parser.started, !parser.finished,
           let ask = lastAsk, !ask.recovered, !Self.isCompact(ask.text), let claude = self.exePath {
            // Only retry a rejected launch. Never replay a turn that could already have acted.
            if let actions = ask.actions { log.actions = actions + (log.actions ?? []) }
            self.parser = nil
            process = nil
            run(ask.text, claude: claude, title: ask.title, onStage: ask.onStage, fresh: true, fromHome: homeRequest, recovered: true)
            return
        }
        parser.closeOpen()
        // SIGTERM ends the CLI either by the signal itself or by its handler (exit 143).
        let signal: Int32? = killed ? status : (status > 128 && status <= 128 + 31 ? status - 128 : nil)
        if steer != nil {
            // The run stopped to read the user's message: no error line (2026-10-03: a steer showed
            // "Claude quit (code 15).").
        } else if stopped {
            parser.messages.append(ChatMessage(role: .error, text: "Stopped."))
        } else if !parser.finished, let signal, signal == SIGTERM || signal == SIGKILL || signal == SIGINT || signal == SIGHUP {
            parser.messages.append(ChatMessage(role: .error, text: "The chat was stopped from outside Takes (signal \(signal))."))
        } else if !parser.finished && status != 0 {
            let why = why.trimmingCharacters(in: .whitespacesAndNewlines)
            parser.messages.append(ChatMessage(role: .error, text: why.isEmpty ? "The chat quit (code \(status))." : String(why.suffix(400))))
        } else if !parser.finished && parser.messages.last?.role != .error {
            // Exit 0 with no end of the run: pi did this once (2026-10-12) and the chat said nothing.
            parser.messages.append(ChatMessage(role: .error, text: "The chat ended without an answer. Send your message again."))
        } else if parser.finished && agent.adapter.answersEveryTurn && !parser.answered {
            // Codex or pi ended the turn cleanly with no text and no error: say so, never go quiet.
            parser.messages.append(ChatMessage(role: .error, text: "The chat ended without an answer. Send your message again."))
        }
        // The run ended on a lost connection: go on by itself once the Mac is back online.
        // Only a conversation that exists can go on.
        let last = parser.messages.last
        let dropped = !stopped && !killed && steer == nil && last?.role == .error && (log.started || parser.started)
            && Self.isConnectionError((last?.text ?? "") + " " + why)
        // The MCP may have marked rules seen whose tool result never reached the conversation.
        if steer != nil || stopped || signal != nil || !parser.finished || dropped { forgetRules() }
        // A resume that fails before the conversation exists would fail again: start over next time.
        if parser.started { log.started = true }
        if let t = parser.thread { log.thread = t }
        messages = parser.messages
        context = parser.context
        if let c = clock {
            let outcome = stopped ? "stopped" : steer != nil ? "steered" : last?.role == .error ? "error" : "ok"
            Perf.note(c.line(outcome: outcome))
            clock = nil
        }
        self.parser = nil
        process = nil
        running = false
        letSleep()
        unread = true
        save()
        if dropped, resumes < 3, let ask = lastAsk {
            resumeWhenOnline(title: ask.title, onStage: ask.onStage)
        } else if let steer, let ask = lastAsk, let claude = self.exePath {
            self.steer = nil
            run(steer, claude: claude, title: ask.title, onStage: ask.onStage)
        } else if !stopped, !queued.isEmpty, let ask = lastAsk, let claude = self.exePath {
            // Also after a kill from outside: what the user sent while it ran goes on in the same
            // conversation, with no tap from him (2026-10-03).
            runQueued(claude: claude, title: ask.title, onStage: ask.onStage, cutOff: !parser.finished)
        }
        // Idle with nothing waiting: a job that ended meanwhile may tell it now (JobBoard).
        if !running, !stopped, !reconnecting, queued.isEmpty, let session {
            NotificationCenter.default.post(name: .takesChatIdle, object: session)
        }
    }

    /// Sends the queue as one message. /compact goes alone, the rest waits for it.
    private func runQueued(claude: String, title: String, onStage: URL?, cutOff: Bool) {
        guard !queued.isEmpty else { return }
        let next: String
        let fromHome = queuedItems.prefix { !Self.isCompact($0.text) }.contains(where: \.fromHome)
        if Self.isCompact(queued[0]) {
            next = queuedItems.removeFirst().text
        } else {
            let n = queued.firstIndex(where: Self.isCompact) ?? queued.count
            next = queued[..<n].joined(separator: "\n\n")
            queuedItems.removeFirst(n)
        }
        // A message the panel shows already (a steer saved at a quit) is not shown twice.
        if messages.last(where: { $0.role == .user })?.text != next { append(ChatMessage(role: .user, text: next)) }
        // Claude hears that its last run did not finish; the panel shows only the user's words.
        let ask = cutOff && !Self.isCompact(next) ? Self.cutOffNote + next : next
        // A /compact that goes first leaves the fresh ask for the run after it.
        let fresh = freshNext && !Self.isCompact(next)
        if fresh { freshNext = false }
        run(ask, claude: claude, title: title, onStage: onStage, fresh: fresh, fromHome: fromHome)
    }

    static let cutOffNote = "(Your last run was cut off before it finished. Check what you already did before you repeat a step.)\n\n"

    /// The last messages as plain lines, for a new conversation to pick up from.
    static func recap(_ messages: some Collection<ChatMessage>) -> String {
        messages.suffix(30).compactMap { m in
            switch m.role {
            case .user: return "The user: \(m.text)"
            case .claude: return "You: \(m.text)"
            case .tool: return "  (\(m.text))"
            case .error: return nil
            }
        }.joined(separator: "\n")
    }

    /// The user did something on the board (2026-10-19): The user wants every button, toggle and
    /// refresh visible in the chat, and the agent to know about it, so he can talk about what
    /// happened. The panel gets a line of its own; the agent gets `agent` (or the line) in front of
    /// the next message, without a reply now. `running` shows a spinner until the same id is
    /// updated with the result. A running line is not told to the agent: its result is.
    @discardableResult
    func action(_ line: String, agent: String? = nil, update id: UUID? = nil, running: Bool = false, failed: Bool = false,
                now: Date = Date()) -> UUID {
        var m = ChatMessage(role: .tool, text: line, toolID: ChatMessage.actionNote, done: !running)
        m.failed = failed ? true : nil
        if let id, let i = messages.firstIndex(where: { $0.id == id }) {
            m.id = id
            m.at = messages[i].at
            messages[i] = m
            if let j = parser?.messages.firstIndex(where: { $0.id == id }) { parser?.messages[j] = m }
        } else {
            messages.append(m)
            if parser != nil { parser?.messages.append(m) }
        }
        if !running {
            let time = now.formatted(date: .omitted, time: .shortened)
            log.actions = Array(((log.actions ?? []) + ["\(time): \(agent ?? line)"]).suffix(40))
        }
        save()
        return m.id
    }

    /// What the board actions say to the agent, once; nil when there were none.
    func takeActions() -> String? {
        guard let a = log.actions, !a.isEmpty else { return nil }
        log.actions = nil
        return "What the user did on this board since their last message (oldest first). They saw each line in the chat:\n"
            + a.map { "- \($0)" }.joined(separator: "\n")
    }

    private func append(_ m: ChatMessage) {
        messages.append(m)
        if parser != nil { parser?.messages.append(m) }
        save()
    }

    private func save() {
        if log.messages != messages { log.updated = Date() }
        log.messages = messages
        log.context = context
        log.draft = draft.isEmpty ? nil : draft
        if session != nil {
            follow()
            guard let now = session, FileManager.default.fileExists(atPath: now.path) else { return }
            Self.write(log, to: file, create: false)
        } else {
            Self.write(log, to: file, create: true)
        }
    }
}

/// One chat per session folder, kept while the app runs so a reply goes on when you switch.
@MainActor
@Observable
final class ChatHub {
    /// Open or shut, as at the last quit.
    /// Open and in the half screen on the first launch.
    var open = UserDefaults.standard.object(forKey: "chatOpen") as? Bool ?? true {
        didSet { UserDefaults.standard.set(open, forKey: "chatOpen") }
    }
    /// Half screen: the chat takes the right side of the window instead of floating.
    var docked = UserDefaults.standard.object(forKey: "chatDocked") as? Bool ?? true {
        didSet { UserDefaults.standard.set(docked, forKey: "chatDocked") }
    }
    /// Record keeps the script in its right column. The chat button there, or a button that asks
    /// from Record (React to a video), puts the chat in that column instead (2026-10-09). Off
    /// when it closes there or you leave Record.
    var onRecord = false
    private var chats: [URL: ClaudeChat] = [:]
    /// The Performance board's chat. Not tied to a session.
    let board = ClaudeChat(session: nil)
    /// The Comments board's chats: one finds posts, one posts approved comments. Two chats, so
    /// both can run at once (2026-10-02).
    let comments = ClaudeChat(session: nil, board: "comments")
    let commentsPost = ClaudeChat(session: nil, board: "comments-post")
    /// The Styles board's chat: new styles, previews, fixes to parts.
    let styles = ClaudeChat(session: nil, board: "styles")
    /// Which of the two the Comments panel shows: "find" or "post".
    var commentsLane = "find"
    var commentsChat: ClaudeChat { commentsLane == "post" ? commentsPost : comments }

    /// The app quits: stop every running reply and save where it got to.
    func stopAll() {
        // Session and plugin chats are made on first use: remember which ones were cut off, so
        // the next launch makes them and they go on (`resume`). The fixed boards go on anyway.
        let cut = Self.Resume(sessions: chats.values.filter(\.running).compactMap { $0.session?.path },
                              boards: boards.filter { $0.value.running }.map(\.key))
        chats.values.forEach { $0.quit() }; boards.values.forEach { $0.quit() }
        board.quit(); comments.quit(); commentsPost.quit(); styles.quit()
        if !cut.sessions.isEmpty || !cut.boards.isEmpty {
            try? FileManager.default.createDirectory(at: ClaudeChat.boardFolder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(cut).write(to: Self.resumeFile, options: .atomic)
        }
    }

    struct Resume: Codable { var sessions: [String]; var boards: [String] }
    nonisolated static var resumeFile: URL { ClaudeChat.boardFolder.appending(path: "resume.json") }

    /// At launch: the chats a quit cut off send their saved "go on" (and what waited with it).
    func resume() {
        guard let d = try? Data(contentsOf: Self.resumeFile), let r = try? JSONDecoder().decode(Resume.self, from: d) else { return }
        try? FileManager.default.removeItem(at: Self.resumeFile)
        for path in r.sessions where FileManager.default.fileExists(atPath: path) {
            chat(URL(fileURLWithPath: path)).sendPending()
        }
        for name in r.boards { boardChat(name).sendPending() }
    }

    /// A plugin board's own chat, made on first use (Plugins/). Its context comes from
    /// `ClaudeChat.boardContexts` under the same name.
    private var boards: [String: ClaudeChat] = [:]
    func boardChat(_ name: String) -> ClaudeChat {
        if let c = boards[name] { return c }
        let c = ClaudeChat(session: nil, board: name)
        boards[name] = c
        return c
    }

    /// A board's chat if it was made already. Never makes one, so a view can read it (2026-10-14).
    func existingBoardChat(_ name: String) -> ClaudeChat? { boards[name] }

    /// The chat of a session, if it has one open this run. Never makes one (the sidebar asks).
    func existing(_ session: URL) -> ClaudeChat? { chats[session.standardizedFileURL] }

    /// Every session chat opened this run (the phone server watches them).
    var all: [ClaudeChat] { Array(chats.values) }

    func chat(_ session: URL) -> ClaudeChat {
        let key = session.standardizedFileURL
        if let c = chats[key] { return c }
        // A renamed or moved session: its chat (maybe still replying) goes on under the new folder.
        for (old, c) in chats where c.follow() || (c.session != old) {
            chats[old] = nil
            if let now = c.session { chats[now] = c }
        }
        if let c = chats[key] { return c }
        let c = ClaudeChat(session: key)
        chats[key] = c
        return c
    }
}

// MARK: - The panel

/// The round button at the bottom right, and the panel it opens.
struct ChatCorner: View {
    @Environment(AppModel.self) var app
    var hub: ChatHub
    var doc: SessionDoc
    /// Record: the docked chat does not show there, so the button opens
    /// it on the Script tab.
    var away = false

    var body: some View {
        ChatCornerBody(hub: hub, target: ChatTarget(hub: hub, doc: doc), away: away && hub.docked)
            .id(doc.url)
    }
}

/// The Performance board's round button and panel.
struct BoardChatCorner: View {
    var hub: ChatHub
    var comments = false
    var styles = false
    /// A plugin board's chat (`hub.boardChat`).
    var target: ChatTarget? = nil
    var body: some View {
        ChatCornerBody(hub: hub, target: target ?? (comments ? ChatTarget.comments(hub)
                                       : styles ? ChatTarget(chat: hub.styles, title: "Styles", session: nil)
                                                  : ChatTarget(chat: hub.board, title: "Performance", session: nil)))
            .id(target?.chat.boardName ?? (comments ? hub.commentsLane : styles ? "styles" : "board"))
    }
}

/// Which conversation a panel shows: a session's, or the board's (`session` nil).
struct ChatTarget {
    let chat: ClaudeChat
    let title: String
    let session: URL?

    struct Identity: Hashable {
        let chat: ObjectIdentifier
        let session: URL?
    }

    var identity: Identity { Identity(chat: ObjectIdentifier(chat), session: session?.standardizedFileURL) }

    init(chat: ClaudeChat, title: String, session: URL?) {
        self.chat = chat; self.title = title; self.session = session
    }

    @MainActor init(hub: ChatHub, doc: SessionDoc) {
        self.init(chat: hub.chat(doc.url), title: doc.meta.title, session: doc.url)
    }

    /// The Comments chat the panel shows now: finding or posting.
    @MainActor static func comments(_ hub: ChatHub) -> ChatTarget {
        ChatTarget(chat: hub.commentsChat, title: hub.commentsLane == "post" ? "Comments · posting" : "Comments · finding", session: nil)
    }
}

/// Where the half-screen chat goes. `replace`: it takes the place of the content (the right
/// pane next to the player); else it sits beside the content as a column.
struct ChatSlot<Content: View>: View {
    var hub: ChatHub
    let target: ChatTarget?
    var replace = false
    var active = true
    @ViewBuilder var content: Content
    /// The docked chat's share of the window: drag its left edge (2026-10-09). Kept for every slot.
    @AppStorage("chat.dockRatio") private var ratio = 0.42

    init(hub: ChatHub, target: ChatTarget?, replace: Bool = false, active: Bool = true,
         @ViewBuilder content: () -> Content) {
        self.hub = hub; self.target = target; self.replace = replace; self.active = active
        self.content = content()
    }

    init(hub: ChatHub, doc: SessionDoc?, replace: Bool = false, active: Bool = true,
         @ViewBuilder content: () -> Content) {
        self.init(hub: hub, target: doc.map { ChatTarget(hub: hub, doc: $0) }, replace: replace,
                  active: active, content: content)
    }

    // One layout in every state, so the content (and a video playing in it) is never rebuilt
    // when the chat opens, docks or floats (2026-09-30).
    // The docked chat stays mounted while docked, also in the slot that is out of sight, and the
    // page keeps its width (2026-10-04). It moved between the Record slot and the full-window tabs'
    // slot on every switch: building a long chat again, and laying out every kept tab at a new width,
    // made a switch two to three times slower (ZBenchTabs: ~110 ms, now ~50). The copy out of sight
    // is frozen (`chatLive`), so a streamed word redraws one copy only (ZBenchStream).
    var body: some View {
        let docked = hub.open && hub.docked && target != nil
        let show = docked && active
        return GeometryReader { g in
            let width = min(max(360, g.size.width * ratio), max(360, g.size.width - 420))
            // The content takes its new width at once; only the chat slides. Squeezed frame
            // by frame, a grid of tiles or a video reflows on every step (2026-10-02).
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, docked && !replace ? width + 1 : 0)
                .transaction(value: docked) { $0.animation = nil }
                .overlay(alignment: .trailing) {
                    if docked, let target {
                        HStack(spacing: 0) {
                            if !replace {
                                Rectangle().fill(Theme.border).frame(width: 1)
                                    .overlay {
                                        Color.clear.frame(width: 10).contentShape(Rectangle())
                                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("chatSlot"))
                                                .onChanged { v in ratio = min(max(1 - v.location.x / g.size.width, 0.25), 0.7) })
                                            .onTapGesture(count: 2) { ratio = 0.42 }
                                            .help("Drag to resize the chat. Double-click for the default width.")
                                    }
                            }
                            DockedChat(hub: hub, target: target)
                                .frame(width: replace ? nil : width)
                                .environment(\.chatLive, show)
                        }
                        .opacity(show ? 1 : 0)
                        .liveLayer(show)
                        .transition(replace ? .opacity.combined(with: .offset(x: 16)) : .move(edge: .trailing).combined(with: .opacity))
                    }
                }
        }
        .coordinateSpace(name: "chatSlot")
        .animation(Theme.spring, value: docked)
    }
}

private struct DockedChat: View {
    var hub: ChatHub
    let target: ChatTarget
    var body: some View {
        ChatPanel(hub: hub, chat: target.chat, target: target, docked: true)
            .id(target.identity)
            .onAppear { target.chat.unread = false }
    }
}

private struct ChatCornerBody: View {
    @Environment(AppModel.self) var app
    var hub: ChatHub
    var chat: ClaudeChat
    let target: ChatTarget
    var away = false
    @State private var hover = false
    /// The user drags the button off things it covers (2026-10-14). One place for every page,
    /// kept across launches; double-click puts it back in the corner.
    @AppStorage("chatCornerX") private var movedX = 0.0
    @AppStorage("chatCornerY") private var movedY = 0.0
    @State private var drag = CGSize.zero
    @State private var dragging = false

    init(hub: ChatHub, target: ChatTarget, away: Bool = false) {
        self.hub = hub; self.chat = target.chat; self.target = target; self.away = away
    }

    /// The chat shows here, open: on Record only when it took the right column.
    private var open: Bool { hub.open && (!away || hub.onRecord) }
    @State private var openComments = 0

    var body: some View {
        let _ = Perf.body("ChatCornerBody")
        VStack(alignment: .trailing, spacing: 12) {
            if hub.open && !hub.docked {
                ChatPanel(hub: hub, chat: chat, target: target)
                    .id(target.identity)
                    .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                if !open, let session = target.session, let job = app.jobs.pill(session) {
                    JobPill(job: job) { if away { hub.onRecord = true }; hub.open = true }
                } else if openComments > 0 && !chat.running && !open { handOff }
                button
            }
        }
        .offset(shift)
        .opacity(open && hub.docked ? 0 : 1)
        .liveLayer(!(open && hub.docked))
        .animation(Theme.spring, value: hub.open)
        .animation(Theme.spring, value: hub.docked)
        .animation(Theme.spring, value: hover)
        .animation(Theme.spring, value: openComments > 0 && !chat.running)
        .animation(Theme.motion, value: chat.unread)
        .onChange(of: hub.open) { _, open in if open { chat.unread = false } }
        .onAppear(perform: countComments)
        .onReceive(NotificationCenter.default.publisher(for: .takesFilesChanged)) { n in
            if let session = target.session, FileWatch.touches(n, session) { countComments() }
        }
    }

    /// One click hands the open comments to Claude, without opening the chat.
    private var handOff: some View {
        Button {
            chat.send(ClaudeChat.commentsAsk, title: target.title, onStage: app.preview)
        } label: {
            Label("Let Takes fix \(openComments) comment\(openComments == 1 ? "" : "s")", systemImage: "text.bubble.fill")
                .font(Theme.sans(12.5, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 34)
                .background(Theme.accent, in: Capsule())
                .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
        }
        .buttonStyle(PressStyle())
        .help("Takes reads your open comments, fixes them and replies to each one")
        .transition(.scale(scale: 0.9, anchor: .trailing).combined(with: .opacity))
    }

    private func countComments() {
        openComments = target.session.map { CommentStore.read($0).comments.filter(\.open).count } ?? 0
    }

    /// Where the corner sits now. The open panel (390 × 560) must still fit in the window.
    private var shift: CGSize {
        var x = movedX + drag.width, y = movedY + drag.height
        if open && !hub.docked, let size = Self.windowSize {
            x = max(x, -(size.width - 520)); y = max(y, -(size.height - 700))
        }
        return CGSize(width: min(0, x), height: min(0, y))
    }

    private static var windowSize: CGSize? { (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView?.bounds.size }

    private var move: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in dragging = true; hover = true; drag = v.translation }
            .onEnded { v in
                // Stays in the window: the button never hides under the sidebar edge or the top bar.
                let size = Self.windowSize ?? CGSize(width: 1400, height: 900)
                movedX = min(0, max(-(size.width - 140), movedX + v.translation.width))
                movedY = min(0, max(-(size.height - 160), movedY + v.translation.height))
                drag = .zero
                DispatchQueue.main.async { dragging = false }
            }
    }

    private var button: some View {
        Button {
            guard !dragging else { return }
            if away { hub.onRecord = true; hub.open = true } else { hub.open.toggle() }
        } label: {
            ZStack {
                Rectangle().fill(open ? Theme.ink : Theme.accent)
                if open {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.paper)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    // Like the app icon (2026-10-03): the mascot sits on the bottom of the
                    // circle and the edge cuts its body, so it does not float in blue.
                    LiveMascot(mood: chat.mood, size: 44).offset(y: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 46, height: 46)
            // One clip for fill and mascot: two soft circle edges on top of each other left a
            // thin blue ring around the white (2026-10-03).
            .clipShape(Circle())
            .overlay(alignment: .topTrailing) {
                if chat.unread && !open {
                    Circle().fill(Theme.accent).frame(width: 11, height: 11)
                        .overlay(Circle().strokeBorder(Theme.paper, lineWidth: 2))
                        .offset(x: 1, y: -1)
                        .transition(.scale)
                }
            }
            .scaleEffect(hover ? 1.06 : 1)
            .shadow(color: .black.opacity(0.18), radius: hover ? 12 : 8, y: 4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .highPriorityGesture(move)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            withAnimation(Theme.spring) { movedX = 0; movedY = 0 }
        })
        .help(away ? "Talk to Takes (⇧⌘L). Drag to move it." : open ? "Close the chat (⇧⌘L)" : "Talk to Takes about this session (⇧⌘L). Drag to move it; double-click puts it back.")
    }
}

struct ChatPanel: View {
    @Environment(AppModel.self) var app
    var hub: ChatHub
    var chat: ClaudeChat
    let target: ChatTarget
    var docked = false
    @Environment(\.boardLayouts) private var layouts
    @Environment(\.boardShot) private var shot
    @Environment(\.chatProbeOverride) private var probeOverride
    @Environment(\.chatLive) private var live
    @State private var openComments = 0
    @State private var tools = false
    /// Hides the tools 2.5 s after the pointer leaves them, unless it comes back first.
    @State private var hideTools: Task<Void, Never>?
    @State private var showHistory = false
    @AppStorage("claudeAccess") private var access = "bypassPermissions"
    @State private var dropping = false

    @State private var owner = UUID()
    @State private var commands = ChatCommandRows()
    @State private var viewport = ChatViewportReading()

    var body: some View {
        let _ = Perf.body("ChatPanel")
        let jobRows = live ? target.session.map { app.jobs.row($0) } ?? [] : []
        let offered = live ? ChatSections.pictureOffer(empty: !chat.hasMessages, rows: chat.hasMessages || chat.running,
                                                       jobs: !jobRows.isEmpty, commands: commands.hasRows,
                                                       queued: !chat.queuedItems.isEmpty) : ChatSections.panel
        let plan = BoardRouting.chatPlan(offered: offered, layout: live ? layouts.of("chat") : nil)
        let _ = shot?.offer("chat", plan.offered)
        let _ = shot?.plans.updateValue(plan, forKey: "chat")
        return VStack(spacing: 0) {
            if live { lane("header", ids: plan.children["header"] ?? []) }
            BoardRegion(board: "chat", name: "viewport", resolved: true) {
                decoration("chat.transcript", region: "viewport", at: .before, plan: plan)
                messages(plan)
                    .modifier(BoardMark(kind: "section", id: "chat.transcript", board: "chat"))
                decoration("chat.transcript", region: "viewport", at: .after, plan: plan)
            }
            BoardRegion(board: "chat", name: "composer", resolved: true) {
                decoration("chat.composer", region: "composer", at: .before, plan: plan)
                ChatComposer(chat: chat, target: target, openComments: openComments) {
                    lane("tray", ids: plan.children["tray"] ?? [])
                }
                .modifier(BoardMark(kind: "section", id: "chat.composer", board: "chat"))
                decoration("chat.composer", region: "composer", at: .after, plan: plan)
            }
        }
        .environment(\.boardPlan, plan)
        .background {
            if live {
                let offered = Set(plan.owners.keys).subtracting(plan.fallbacks.keys)
                if let probeOverride { probeOverride(scope, offered) }
                else { Plugins.chatProbe(scope, offered: offered) }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport.size = $0 }
        .task(id: live ? chat.commandPollRun(showingRows: commands.hasRows) : nil) {
            let run = live ? chat.commandPollRun(showingRows: commands.hasRows) : nil
            await commands.poll(run, currentRun: { chat.agentRun })
        }
        .frame(width: docked ? nil : 390, height: docked ? nil : 560)
        .frame(maxWidth: docked ? .infinity : nil, maxHeight: docked ? .infinity : nil)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: docked ? 0 : 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: 0.5).opacity(docked ? 0 : 1))
        .overlay { if dropping { DropHint() } }
        .onDrop(of: ChatAttach.types, isTargeted: $dropping) { ChatAttach.take($0, into: chat) }
        // Docked, the panel has no shadow at all (a clear one still costs a full trace).
        .background { if !docked { Color.clear.cardShadow(RoundedRectangle(cornerRadius: 16), fill: Theme.raised, color: .black.opacity(0.16), radius: 28, y: 14) } }
        .onAppear { countComments() }
        .onReceive(NotificationCenter.default.publisher(for: .takesFilesChanged)) { n in
            if let session = target.session, FileWatch.touches(n, session) { countComments() }
        }
        .background { if let session = target.session { SeenNotices(session: session) } }
        .menuLayer()
        .onDisappear { hideTools?.cancel(); commands.close() }
    }

    private var scope: ChatSectionScope {
        ChatSectionScope(owner: owner, target: target, snapshot: { id in snapshots(id)[id] }, part: nativePart,
                         picture: frozen)
    }

    private func frozen() -> ChatReading {
        ChatReading(session: target.session?.path, board: target.session == nil ? chat.boardName : nil,
                    title: target.title, agent: chat.agent.name, context: chat.context?.fraction, docked: docked,
                    running: chat.running, focused: KeyRouter.isTyping(NSApp?.keyWindow?.firstResponder),
                    placeholder: chat.messagePlaceholder, draft: String(chat.draft.prefix(16_384)),
                    attachmentNames: chat.attachments.prefix(16).map(\.lastPathComponent),
                    messages: Array(chat.messages.suffix(120)),
                    jobs: Array((target.session.map { app.jobs.row($0) } ?? []).prefix(50)),
                    commands: Array(commands.rows.prefix(50)), pid: chat.agentPID,
                    queue: chat.queuedItems.prefix(50).map { .init(id: $0.id.uuidString, text: CopilotAsk.shown($0.text)) },
                    width: viewport.size.width, height: viewport.size.height, offset: viewport.offset, now: .now)
    }

    @ViewBuilder private func lane(_ name: String, ids: [String]) -> some View {
        if !ids.isEmpty {
            BoardRegion(board: "chat", name: name, resolved: true) {
                ChatAccessoryLane(ids: ids, region: name, height: viewport.size.height) { id, laneHeight in
                    BoardSections(board: "chat", available: [id], region: name,
                                  snapshotSource: source(laneHeight: laneHeight)) { _ in native(id) }
                }
                .transaction { $0.animation = nil }
            }
        }
    }

    private func source(_ placement: BoardSnapshotSource.Placement? = nil, laneHeight: CGFloat? = nil) -> BoardSnapshotSource {
        var source = BoardSnapshotSource { [:] }
        source.placement = placement
        source.chat = scope
        source.chatLaneHeight = laneHeight
        return source
    }

    @ViewBuilder private func decoration(_ id: String, region: String, at placement: BoardSnapshotSource.Placement,
                                        plan: BoardPlan) -> some View {
        if live, plan.fallbacks[id] == nil {
            ChatAccessoryLayout(spacing: 0, limit: ChatAccessoryLayout.placementLimit(viewport.size.height)) {
                BoardSections(board: "chat", available: [id], region: region, snapshotSource: source(placement)) { _ in EmptyView() }
            }
            .clipped().contentShape(Rectangle())
        }
    }

    @ViewBuilder private func native(_ id: String) -> some View {
        switch id {
        case "chat.header": header
        case "chat.jobs": if let session = target.session { JobsRow(session: session, marks: true) }
        case "chat.commands":
            VStack(spacing: 6) {
                ForEach(commands.rows) { command in commandChip(command) }
            }
        case "chat.queued":
            VStack(spacing: 8) {
                ForEach(chat.queuedItems) { item in queueChip(item) }
            }
        default: empty
        }
    }

    private func commandChip(_ command: AgentCommand, valid: @escaping @MainActor () -> Bool = { true }) -> some View {
        AgentCommandChip(command: command, open: { url in
            commands.act(command, currentRun: { chat.agentRun }, valid: valid, open: url)
        }) {
            commands.act(command, currentRun: { chat.agentRun }, valid: valid)
        }
        .modifier(BoardMark(kind: "part", id: "chat.command", board: "chat", owner: "chat.commands", key: command.id))
    }

    private func queueChip(_ item: ClaudeChat.QueueItem, valid: @escaping @MainActor () -> Bool = { true }) -> some View {
        QueuedChip(text: CopilotAsk.shown(item.text), help: "Queued: sent when Takes is done") {
            if valid() { chat.unqueue(item.id) }
        }
        .modifier(BoardMark(kind: "part", id: "chat.queued_item", board: "chat", owner: "chat.queued", key: item.id.uuidString))
    }

    private func nativePart(_ name: String, _ key: String?, valid: @escaping @MainActor () -> Bool) -> AnyView? {
        switch name {
        case "chat.header_tools": return AnyView(headerTools.disabled(!valid()))
        case "chat.agent": return AnyView(agentLine.disabled(!valid()))
        case "chat.job":
            guard let session = target.session, let job = app.jobs.row(session).first(where: { $0.id == key }) else { return nil }
            return AnyView(JobsRow(session: session, marks: true, only: job, valid: valid))
        case "chat.command":
            return commands.rows.first { $0.id == key }.map { AnyView(commandChip($0, valid: valid)) }
        case "chat.queued_item":
            return chat.queuedItems.first { $0.id.uuidString == key }.map { AnyView(queueChip($0, valid: valid)) }
        default: return nil
        }
    }

    /// Read only the fields requested by the target.
    private func snapshots(_ id: String) -> BoardSnapshotSource.Values {
        guard live else { return [:] }
        let values: [String: Any]
        switch id {
        case "chat.header":
            values = ["title": target.title, "agent": chat.agent.name, "running": chat.running,
                      "context": chat.context?.fraction ?? NSNull(), "docked": docked]
        case "chat.empty":
            let intro = ClaudeChat.boardIntros[chat.boardName].map { i in
                ["title": i.title, "line": i.line, "asks": i.asks.map { ["label": $0.0, "ask": $0.1] }] as [String: Any]
            }
            values = ["agent": chat.agent.name, "open_comments": openComments, "intro": intro ?? NSNull()]
        case "chat.transcript", "chat.rows":
            let last = chat.messages.suffix(50).map(\.sectionRow)
            values = ["count": chat.messages.count, "messages": last, "running": chat.running]
        case "chat.composer":
            values = ["draft": ChatSections.sampleText(chat.draft, bytes: 16_384), "running": chat.running, "queued": chat.queuedItems.count,
                      "attachments": chat.attachments.count]
        case "chat.jobs":
            let jobs = target.session.map { app.jobs.row($0) } ?? []
            guard !jobs.isEmpty else { return [:] }
            values = ["count": jobs.count, "jobs": jobs.prefix(50).map { $0.chatSample }]
        case "chat.commands":
            let rows = commands.sectionRows
            guard !rows.isEmpty else { return [:] }
            values = ["pid": chat.agentPID.map { Int($0) } ?? NSNull(), "commands": rows.prefix(50).map { $0.chatSample }]
        case "chat.queued":
            let items = chat.queuedItems.prefix(50)
            guard !items.isEmpty else { return [:] }
            values = ["count": chat.queuedItems.count, "rows": items.map { ChatSections.sampleText(CopilotAsk.shown($0.text)) },
                      "items": items.map { ["id": $0.id.uuidString, "text": ChatSections.sampleText(CopilotAsk.shown($0.text))] }]
        default: return [:]
        }
        return [id: ChatSections.who(chat, target).merging(values) { _, value in value }]
    }

    private var header: some View {
        HStack(spacing: 10) {
            PanelMascot(chat: chat)
            VStack(alignment: .leading, spacing: 1) {
                ZStack(alignment: .leading) {
                    // The title sets the height in both states, even at larger text sizes.
                    Text("Takes").font(Theme.display(20)).opacity(chat.celebration.current == nil ? 1 : 0)
                    if let win = chat.celebration.current {
                        Label(win.pose.rawValue, systemImage: "checkmark.circle")
                            .font(Theme.sans(14, .semibold)).foregroundStyle(Theme.live)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                agentLine
            }
            Spacer()
            // Always there once the chat has a conversation (2026-10-03: hidden under 20%, the
            // Comments chat had no way to see or compact its context).
            if chat.hasMessages { ContextMeter(chat: chat, send: send).transition(.opacity) }
            headerTools
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .animation(Theme.motion, value: chat.running)
    }

    @ViewBuilder private var agentLine: some View {
        Group {
            if chat.boardName.hasPrefix("comments") {
                LaneSwitch(hub: hub, find: hub.comments, post: hub.commentsPost)
            } else {
                AgentLine(chat: chat).help(target.title)
            }
        }
        .modifier(BoardMark(kind: "part", id: "chat.agent", board: "chat", owner: "chat.header"))
    }

    private var headerTools: some View {
        HStack(spacing: 10) {
            if tools {
                HStack(spacing: 10) {
                if chat.hasMessages {
                    Button { chat.reset() } label: {
                        Image(systemName: "square.and.pencil").font(.system(size: 13, weight: .medium)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(IconButtonStyle())
                    .help("Clear: start a new conversation")
                    .transition(.opacity)
                }
                TakesMenuButton(help: "Conversations and access") {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12.5, weight: .medium)).frame(width: 26, height: 26)
                        .modifier(IconHover())
                } content: {
                    MenuButton("New conversation", icon: "square.and.pencil", enabled: chat.hasMessages) { chat.reset() }
                    MenuButton("Past conversations…", icon: "clock.arrow.circlepath") { showHistory = true }
                    MenuButton("Compact the conversation", icon: "arrow.down.right.and.arrow.up.left",
                               enabled: chat.hasMessages && !chat.compacting) { send("/compact") }
                    MenuDivider()
                    // Two choices: check rows, not a switch (a switch in this menu looked messy, 2026-10-11).
                    MenuLabel("Access")
                    MenuButton("Full access", icon: "lock.open", detail: "like the terminal",
                               checked: access == "bypassPermissions") { access = "bypassPermissions" }
                    MenuButton("Edit files only", icon: "pencil", checked: access == "acceptEdits") { access = "acceptEdits" }
                    MenuDivider()
                    MenuButton("Runs in \(ClaudeChat.folder.lastPathComponent)", icon: "folder") {
                        NSWorkspace.shared.openSoon(ClaudeChat.folder)
                    }
                }
                .fixedSize()
                .takesPopover(isPresented: $showHistory) {
                    ChatHistory(chat: chat) { showHistory = false }
                }
                Button { hub.docked.toggle() } label: {
                    Image(systemName: docked ? "rectangle.inset.bottomright.filled" : "rectangle.righthalf.inset.filled")
                        .font(.system(size: 13, weight: .medium)).frame(width: 26, height: 26)
                }
                .buttonStyle(IconButtonStyle())
                .help(docked ? "Float the chat in the corner" : "Half screen")
                if docked {
                    // On Record the script comes back; elsewhere the chat stays open.
                    Button { if hub.onRecord { hub.onRecord = false } else { hub.open = false } } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(IconButtonStyle())
                    .help("Close the chat (⇧⌘L)")
                }
                }
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.85, anchor: .trailing)),
                    removal: .move(edge: .trailing).combined(with: .opacity)))
            }
            Button { withAnimation(Theme.spring) { tools.toggle() } } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                    .rotationEffect(.degrees(tools ? 90 : 0))
                    .foregroundStyle(tools ? Theme.accent : Theme.ink)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(IconButtonStyle())
            .help(tools ? "Hide the tools" : "New chat, history, script beside, layout, close")
        }
        .onHover(perform: hoverTools)
        .modifier(BoardMark(kind: "part", id: "chat.header_tools", board: "chat", owner: "chat.header"))
    }

    private func hoverTools(_ inside: Bool) {
        hideTools?.cancel()
        if inside {
            if !tools { withAnimation(Theme.spring) { tools = true } }
            return
        }
        hideTools = Task { @MainActor in
            // Not while the settings menu or past conversations are open: they hang off a tool.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.5))
                if Task.isCancelled { return }
                if !showHistory && !MenuPanel.shared.isOpen { break }
            }
            withAnimation(Theme.spring) { tools = false }
        }
    }

    /// A plain VStack, not a LazyVStack. On 2026-10-01 Takes froze at 100% CPU as a reply with a
    /// file card came in: the sample showed SwiftUI stuck in one update, laying out this lazy
    /// stack (it builds and drops rows while it lays them out) again and again. A chat is short
    /// enough to lay out in full. It stays at the bottom by itself as the reply streams in,
    /// without an animated scroll per word.
    /// A message you send scrolls to the very bottom, also when you had scrolled up: your
    /// message and the working mascot under it are in sight (2026-10-09).
    private func messages(_ plan: BoardPlan) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if plan.children["messages"]?.contains("chat.empty") == true {
                        BoardSections(board: "chat", available: ["chat.empty"], region: "messages",
                                      snapshotSource: source()) { _ in empty }
                    }
                    if live ? plan.children["messages"]?.contains("chat.rows") == true : true {
                        ChatRows(chat: chat)
                            .modifier(BoardMark(kind: "section", id: "chat.rows", board: "chat"))
                    }
                    Color.clear.frame(height: 1).id(Self.end)
                        .modifier(BoardMark(kind: "child", id: "chat.end", board: "chat", owner: "chat.transcript"))
                }
                .environment(\.boardRegion, BoardRegionName(board: "chat", name: "messages"))
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .environment(\.openURL, ChatReply.links(app))
            .modifier(BoardMark(kind: "region", id: "messages", board: "chat"))
            .onScrollGeometryChange(for: ChatViewportReading.Position.self) { geometry in
                .init(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                      atEnd: geometry.visibleRect.maxY >= geometry.contentSize.height - 1)
            } action: { _, position in
                if live {
                    viewport.offset = position.offset
                    if viewport.atEnd != position.atEnd { viewport.atEnd = position.atEnd }
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(viewport.atEnd ? .bottom : .top, for: .sizeChanges)
            .onChange(of: chat.sent) { _, _ in
                // Once now, once after the new row and the mascot are laid out.
                withAnimation(Theme.motion) { proxy.scrollTo(Self.end, anchor: .bottom) }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(Theme.motion) { proxy.scrollTo(Self.end, anchor: .bottom) }
                }
            }
        }
    }

    private static let end = "chat-end"

    private var empty: some View {
        VStack(alignment: .leading, spacing: 14) {
            if chat.boardName == "comments-post" {
                Text("Posting your comments.").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("Post now on the Approved tab runs here, while the Finding chat can look for new posts. Type while it works to steer it.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
            } else if chat.boardName == "comments" {
                Text("Your comment copilot.").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("Run now and Post approved run here, so you see each step. Type while it works to steer it.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    suggestion(CopilotAsk.find(5), "Find 5 posts to comment on")
                    suggestion("What did my last decisions teach you? Suggest new lessons.", "What did you learn?")
                }
            } else if chat.boardName == "styles" {
                Text("Your styles.").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("Takes makes new styles, renders their previews and fixes the parts you comment on.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    suggestion("I left comments on my styles. Read them with get_comments for each style library, fix each part as a new version, and reply to each one.", "Fix my comments")
                    suggestion("Render preview.mp4 and preview.png for every style that has none, from the shared sample clip.", "Render missing previews")
                }
            } else if let intro = ClaudeChat.boardIntros[chat.boardName] {
                Text(intro.title).font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text(intro.line).font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(intro.asks, id: \.0) { label, ask in suggestion(ask, label) }
                }
            } else if target.session == nil && chat.boardName != "board" {
                // A board with no intro of its own: never the Performance asks (2026-10-26, Plan
                // showed "Update the dashboard" to public users, who have no dashboard).
                Text("Ask Takes about \(target.title).").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("It knows this board. Past chats are under the clock.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
            } else if target.session == nil {
                Text("Ask Takes about your numbers.").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("It can refresh this board for you. Past chats are under the clock.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    suggestion("Update the Performance dashboard with the latest LinkedIn and X numbers.", "Update the dashboard")
                    suggestion("Which of my posts did best in the last two weeks, and why?", "What worked lately?")
                }
            } else {
                Text("Ask Takes about this video.").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("It runs \(chat.agent.name), like your terminal, and it knows this session.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    if openComments > 0 { suggestion(commentsAsk, commentsLabel) }
                    suggestion("Make the next edit of this video.", "Make the next edit")
                    suggestion("Write three new hooks for this video and add them with set_hooks.", "Write three hooks")
                }
            }
        }
        .padding(.top, 60)
    }

    private var commentsLabel: String { "Fix my \(openComments) open comment\(openComments == 1 ? "" : "s")" }
    private var commentsAsk: String { ClaudeChat.commentsAsk }

    private func suggestion(_ ask: String, _ label: String) -> some View {
        Button { send(ask) } label: {
            HStack(spacing: 8) {
                Text(label).font(Theme.sans(12.5, .medium))
                Spacer()
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func send(_ text: String) {
        chat.send(text, title: target.title, onStage: target.session == nil ? nil : app.preview)
    }

    private func countComments() {
        openComments = target.session.map { CommentStore.read($0).comments.filter(\.open).count } ?? 0
    }
}

/// How full Claude's context is. A click opens the details with a Compact button: a click that
/// compacted at once looked like Takes started work by itself (Jeremy, 2026-10-06).
/// Its own view, with the mascot beside it: the context and the mood change on each step of a
/// run, and only these two redraw, not the panel's header and its menus (2026-11-06).
private struct ContextMeter: View {
    var chat: ClaudeChat
    let send: (String) -> Void
    @State private var showMeter = false

    var body: some View {
        let c = chat.context
        let f = c?.fraction ?? 0
        let tint = f >= 0.7 ? Theme.accentInk : Theme.muted
        let size = c.map { "\(ChatContext.short($0.used)) of \(ChatContext.short($0.window)) tokens" }
        return Button { showMeter.toggle() } label: {
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Theme.border, lineWidth: 2)
                    Circle().trim(from: 0, to: min(f, 1))
                        .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                if chat.compacting {
                    Text("Compacting").font(Theme.sans(11, .medium))
                } else {
                    Text(c == nil ? "–" : "\(Int((f * 100).rounded()))%").font(Theme.sans(11, .medium)).monospacedDigit()
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6).frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(IconButtonStyle())
        .help(chat.compacting ? "Compacting the conversation" : "How much of this conversation Takes keeps in mind")
        .disabled(chat.compacting)
        .animation(Theme.motion, value: c)
        .takesPopover(isPresented: $showMeter) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Conversation memory").font(Theme.sans(13, .semibold))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.border)
                        Capsule().fill(tint).frame(width: g.size.width * min(f, 1))
                    }
                }
                .frame(height: 5)
                Text(size.map { "\(Int((f * 100).rounded()))% full: \($0)." } ?? "The size shows after the next reply.")
                    .font(Theme.sans(12, .medium)).monospacedDigit()
                Text("This is the conversation itself, not work that runs. When it is full, Takes compacts it: it keeps a short summary and drops the details. Compact earlier to start a new topic with a clean slate.")
                    .font(Theme.sans(12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(chat.running ? "Compact when Takes is done" : "Compact now") {
                    showMeter = false
                    send("/compact")
                }
                .buttonStyle(AccentButtonStyle(kind: .quiet))
                .disabled(!chat.hasMessages)
            }
            .padding(14)
            .frame(width: 260)
        }
    }
}

/// The mascot in the panel's header: it follows the chat's mood.
private struct PanelMascot: View {
    var chat: ClaudeChat
    var body: some View {
        // Home opens the video before the work starts. Reuse this slot for that turn,
        // never cover a message or move the model picker when the result arrives.
        if let win = chat.celebration.current {
            NimoPortrait(pose: win.pose, platforms: win.platforms, size: 46).frame(width: 34, height: 34)
        } else if chat.homeRequest && chat.running {
            let tool = chat.mood == .working ? chat.messages.last?.text : nil
            let pose = NimoPose.activity(chat.mood, tool: tool)
            NimoPortrait(pose: pose, platforms: [], size: 46).frame(width: 34, height: 34)
                .accessibilityElement(children: .ignore).accessibilityLabel(pose.spokenLabel)
        } else { LiveMascot(mood: chat.mood, size: 34) }
    }
}

/// The message box under a chat, with its draft and voice note.
private struct ChatComposer<Tray: View>: View {
    @Environment(AppModel.self) var app
    @Bindable var chat: ClaudeChat
    let target: ChatTarget
    let openComments: Int
    @ViewBuilder var tray: () -> Tray
    @StateObject private var dictation = Dictation()
    @State private var focused = false
    @Environment(\.chatLive) private var live
    @State private var mentions = MentionPicker()

    var body: some View {
        let _ = Perf.body("ChatComposer")
        // The copy out of sight draws an empty box: the draft is shared, so its own box redrew on
        // every key typed in the copy you see (two composers per key; 2026-10-06 audit).
        Group { if live { composer } else { Color.clear.frame(height: 56) } }
            // On the next turn: while the panel animates in, the box is not in the window yet and
            // AppKit gave focus to the first field it found, the session title (2026-10-02).
            // The copy out of sight never takes the keys; it takes them, as a new panel did, when it shows.
            .onAppear { if live { DispatchQueue.main.async { focused = true } } }
            .onChange(of: live) { _, on in
                if on { DispatchQueue.main.async { focused = true } } else { focused = false; dictation.cancel() }
            }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if chat.wasCutOff {
                Button { send(ClaudeChat.goOn) } label: {
                    Label("Continue where Takes stopped", systemImage: "arrow.clockwise")
                        .font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.accentInk)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.accentSoft, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .transition(.opacity.combined(with: .offset(y: 4)))
            }
            if chat.reconnecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("The connection dropped. Takes goes on when the Mac is online.")
                        .font(Theme.sans(11.5)).foregroundStyle(Theme.muted)
                    Button("Stop") { chat.stop() }.buttonStyle(.link).font(Theme.sans(11.5, .medium))
                }
                .transition(.opacity.combined(with: .offset(y: 4)))
            }
            if openComments > 0 && !chat.running && chat.hasMessages, let session = target.session {
                OpenCommentsChip(session: session, count: openComments) { send($0) }
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
            if chat.boardName == "comments" {
                PendingFeedbackChip(store: app.copilot)
            }
            tray()
            if chat.pendingImages > 0 {
                Text("Adding image…").font(Theme.sans(12)).foregroundStyle(Theme.muted)
            }
            if !chat.attachments.isEmpty {
                AttachedFiles(chat: chat)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
            ChatField(
                draft: $chat.draft, focused: $focused, dictation: dictation,
                placeholder: chat.messagePlaceholder,
                running: chat.running, canSend: canSend, micOff: app.isRecording,
                sendHelp: chat.running ? "Queue: sent when Takes is done (Return). ⌘Return steers now." : "Send (Return)",
                stopHelp: "Stop the reply",
                send: { send(chat.draft) }, stop: stop,
                steer: { send(chat.draft, now: true) },
                paste: { ChatAttach.paste(into: chat) },
                mentions: mentions, voiceTitles: { [target.title] })
                .modifier(BoardMark(kind: "child", id: "chat.field", board: "chat", owner: "chat.composer"))
        }
        .padding(12)
        .animation(Theme.motion, value: chat.running)
        .animation(Theme.motion, value: chat.attachments)
        .onChange(of: dictation.problem) { _, why in if let why { app.show(toast: why) } }
        .onAppear { mentions.session = target.session }
        .onChange(of: target.session) { _, s in mentions.session = s; mentions.picked = [] }
        .onDisappear { chat.saveDraft() }
    }

    /// "@comments" alone is not a message: the "Fix my comments" button is for that.
    private var canSend: Bool {
        guard chat.pendingImages == 0 else { return false }
        if !chat.attachments.isEmpty { return true }
        if chat.draft.contains(ClaudeChat.commentsToken) { return !ClaudeChat.withoutCommentsToken(chat.draft).isEmpty }
        return chat.draft.contains { !$0.isWhitespace }
    }

    private func send(_ text: String, now: Bool = false) {
        guard chat.pendingImages == 0 || text != chat.draft else { return }
        var out = text
        // Only what the user typed: not the buttons' own asks, and /compact must stay the whole message.
        let typed = text == chat.draft
        if typed, !chat.attachments.isEmpty {
            out = ChatAttach.message(ClaudeChat.mentionsComments(text) ? ClaudeChat.withoutCommentsToken(text) : text,
                                     files: chat.attachments)
            chat.attachments = []
        }
        if typed {
            if out == text, ClaudeChat.mentionsComments(text) { out = ClaudeChat.withoutCommentsToken(text) }
            if !ClaudeChat.isCompact(out) { out += mentions.take(for: text) }
            if openComments > 0, let session = target.session, !ClaudeChat.isCompact(out) {
                out = ClaudeChat.withComments(out, CommentStore.read(session).comments)
            }
            if chat.boardName == "comments", !ClaudeChat.isCompact(out) {
                out = CopilotAsk.withFeedback(out, app.copilot.pendingFeedback)
            }
        }
        chat.send(out, title: target.title, onStage: target.session == nil ? nil : app.preview, now: now)
        if typed { chat.draft = "" }
    }

    /// Stop also stops the queue: its messages come back into the box.
    private func stop() {
        if !chat.queued.isEmpty {
            chat.draft = (chat.queued + [chat.draft]).filter { !$0.isEmpty }.joined(separator: "\n\n")
            chat.queued = []
        }
        chat.stop()
    }

}

/// The chat panel's mod sections (board chat, 2026-11-11), in screen order: the panel's three parts,
/// the empty state at the top of the transcript, and the parts above the message box. The panel's
/// views are private, so their ids live here.
enum ChatSections {
    nonisolated static let panel = ["chat.header", "chat.transcript", "chat.composer"]
    nonisolated static let accessories = ["chat.jobs", "chat.commands", "chat.queued"]
    nonisolated static let movable = ["chat.header"] + accessories
    nonisolated static func all(empty: Bool, session: Bool) -> [String] {
        [panel[0], panel[1], empty ? "chat.empty" : "chat.rows", panel[2]]
            + (session ? accessories : Array(accessories.dropFirst()))
    }

    nonisolated static func pictureOffer(empty: Bool, rows: Bool, jobs: Bool, commands: Bool, queued: Bool) -> [String] {
        panel + [(empty, "chat.empty"), (rows, "chat.rows"), (jobs, "chat.jobs"),
                 (commands, "chat.commands"), (queued, "chat.queued")].compactMap { $0.0 ? $0.1 : nil }
    }
    nonisolated static func sampleText(_ text: String, bytes: Int = 1024) -> String {
        String(decoding: text.utf8.prefix(bytes), as: UTF8.self)
    }

    /// Which chat a section belongs to: what app.chat_panel takes.
    @MainActor static func who(_ chat: ClaudeChat, _ target: ChatTarget) -> [String: Any] {
        ["session": target.session?.path ?? NSNull(), "board": target.session == nil ? chat.boardName : NSNull()]
    }
}

/// A message waiting for the run to end, with an x to take it back.
struct QueuedChip: View {
    let text: String
    var help = ""
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
            Text(text).font(Theme.sans(12)).foregroundStyle(Theme.muted).lineLimit(2)
            Spacer(minLength: 4)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .buttonStyle(.plain).help("Take it out of the queue")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 10))
        .help(help)
        .transition(.opacity.combined(with: .offset(y: 4)))
    }
}

/// The box the user types in, with the voice note and the send button that stops a run while the
/// box is empty. Takes' chat and the Connections board's Muse both use it.
struct ChatField: View {
    @Binding var draft: String
    var focused: Binding<Bool>
    @ObservedObject var dictation: Dictation
    let placeholder: String
    let running: Bool
    let canSend: Bool
    var micOff = false
    var sendHelp = "Send (Return)"
    var stopHelp = "Stop"
    let send: () -> Void
    let stop: () -> Void
    /// ⌘Return while a run goes: stop it and read the message now. Nil: Return queues only.
    var steer: (() -> Void)?
    /// ⌘V: true when it took the clipboard (files), so the field does not paste text too.
    var paste: (() -> Bool)?
    /// False for a note another button uses (a decline reason): no send arrow.
    var sends = true
    var escape: (() -> Void)?
    /// The @ list (ChatMentions). Nil: the box has none (Muse).
    var mentions: MentionPicker?
    /// Home uses a second row of controls and labels its send arrow for VoiceOver.
    var startLabel: String?
    /// A small control before the mic (the start field: which agent and model does the work).
    var accessory: AnyView?
    var voiceTitles: () -> [String] = { [] }
    @Environment(\.displayScale) private var scale

    @State var link = ChatEditor.Link()

    /// While a run goes, the button stops it; with text in the box it sends instead.
    private var stopping: Bool { running && !canSend }

    private var field: some View {
        let layout = startLabel == nil
            ? AnyLayout(HStackLayout(alignment: .bottom, spacing: DS.Space.s8))
            : AnyLayout(VStackLayout(spacing: DS.Space.s14))
        return layout {
            editor
            if startLabel != nil {
                HStack(spacing: DS.Space.s8) {
                    if let mentions {
                        Button {
                            mentions.shut = nil
                            mentions.lit = 0
                            if Mentions.query(draft, picked: mentions.picked)?.text != "" {
                                draft += draft.last?.isWhitespace == false ? " @" : "@"
                            }
                            focused.wrappedValue = true
                        } label: {
                            Image(systemName: "plus").font(.system(size: DS.FontSize.xl))
                                .frame(width: DS.Space.s28, height: DS.Space.s28)
                        }
                        .buttonStyle(IconButtonStyle())
                        .disabled(dictation.active)
                        .help("Mention a video (@)")
                        .accessibilityLabel("Mention a video")
                    }
                    Spacer()
                    controls
                }
            } else {
                controls
            }
        }
        .modifier(ChatFieldLook(start: startLabel != nil, focused: focused.wrappedValue, scale: scale))
    }

    private var editor: some View {
        let size: CGFloat = startLabel == nil ? 13 : 15
        return ChatEditor(field: self, size: size * TextSize.shared.factor)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(placeholder).font(Theme.sans(size)).foregroundStyle(Theme.faint)
                        .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                } else if startLabel == nil { CommandToken(draft: draft) }
            }
            .padding(.vertical, startLabel == nil ? 7 : 0)
            .padding(.horizontal, startLabel == nil ? 0 : DS.Space.s6)
    }

    @ViewBuilder private var controls: some View {
            if let accessory, !dictation.active { accessory.transition(.opacity) }
            // The voice note is the mic button itself, the same size (2026-10-09): the wide pill
            // took half the box, and the box changing width left wrapped lines cut off at the top.
            if dictation.active {
                MicListening(dictation: dictation) { Task { await dictation.stop() } }
                    .transition(.opacity)
            } else {
                Button { startDictation() } label: {
                    Image(systemName: "mic").font(.system(size: 13, weight: .medium)).frame(width: 28, height: 28)
                }
                .buttonStyle(IconButtonStyle())
                .disabled(micOff || dictation.starting)
                .help(micOff ? "Not while recording a take" : dictation.starting ? "Starting microphone…" : "Voice note: talk, and the words come into the box")
                .transition(.opacity)
            }
            if sends { Button {
                if stopping { stop() } else { submit() }
            } label: {
                if let startLabel {
                    Image(systemName: stopping ? "stop.fill" : "arrow.up")
                        .font(.system(size: DS.FontSize.xl, weight: .medium))
                        .foregroundStyle(canSend || running ? Color.white : Theme.faint)
                        .frame(width: DS.Space.s32, height: DS.Space.s32)
                        .background(canSend || running ? Theme.accent : Theme.surface, in: Circle())
                        .contentShape(Circle())
                        .accessibilityLabel(stopping ? "Stop" : startLabel)
                } else {
                    ChatSendGlyph(enabled: canSend || running, stopping: stopping)
                }
            }
            .buttonStyle(PressStyle())
            .disabled(!canSend && !running && !dictation.active)
            .help(stopping ? stopHelp : sendHelp) }
    }

    var body: some View {
        field.animation(Theme.spring, value: dictation.active)
        // The list stands on the box: a zero-high frame on its top edge, the list growing up from it.
        .overlay(alignment: .top) {
            if let mentions, focused.wrappedValue, case let rows = mentions.rows(draft), !rows.isEmpty {
                MentionMenu(rows: rows, lit: min(mentions.lit, rows.count - 1),
                            hover: { mentions.lit = $0 }, pick: { pick($0, mentions) })
                    .frame(maxWidth: .infinity, maxHeight: 0, alignment: .bottomLeading)
                    .offset(y: -6)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
        }
        .onChange(of: draft) { _, _ in mentions?.lit = 0 }
        .task(id: focused.wrappedValue ? mentions?.request(draft) : nil) {
            if focused.wrappedValue, let mentions, mentions.request(draft) != nil { await mentions.refresh() }
        }
        .onDisappear { dictation.cancel() }
    }

    /// The typed "@words" become "@Name ". Through the editor, so the cursor stays at the end.
    func pick(_ m: Mention, _ mentions: MentionPicker) {
        let old = draft
        let q = Mentions.query(old, picked: mentions.picked)
        mentions.add(m)
        if let q, let editor = link.text, editor.string == old {
            editor.insertText(m.token + " ", replacementRange: NSRange(q.at..<old.endIndex, in: old))
        } else {
            draft = Mentions.pick(m, into: old)
        }
        focused.wrappedValue = true
    }

    private func startDictation() {
        focused.wrappedValue = true
        Task { await dictation.start(into: $draft, titles: voiceTitles()) }
    }

    /// Return or the send button. During a voice note: wait for the last words, then send.
    func submit(steering: Bool = false) {
        let action = steering ? steer ?? send : send
        if dictation.starting { dictation.cancel() }
        guard dictation.active else { action(); return }
        Task { if await dictation.stop() { action() } }
    }
}

/// The box around the field: the chat's, or Home's two-row composer.
private struct ChatFieldLook: ViewModifier {
    let start: Bool
    let focused: Bool
    let scale: CGFloat

    func body(content: Content) -> some View {
        if start {
            let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
            content
                .padding(.horizontal, DS.Space.s14).padding(.top, DS.Space.s20).padding(.bottom, DS.Space.s12)
                .background { shape.fill(Theme.paper).shadow(color: Theme.shadow, radius: DS.Space.s8, y: DS.Space.s2) }
                .overlay(shape.strokeBorder(focused ? Theme.accent.opacity(0.55) : Theme.border, lineWidth: focused ? 1.5 : 1))
                .animation(Theme.motion, value: focused)
        } else {
            content.chatFieldChrome(focused: focused, scale: scale)
        }
    }
}

extension View {
    /// SwiftUI's many-line TextField keeps wrapping at the width it had when you clicked in it: when
    /// the box got wider (the chat panel opening or resized), the words broke at half the box and the
    /// field, sized for the real width, cut the top line off (2026-10-09, ChatFieldTests). The editor's
    /// text area now follows the editor's width.
    func wrapsAtItsWidth(_ focused: Bool) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in FieldWidth.follow() }
            .onChange(of: focused) { _, on in if on { FieldWidth.follow() } }
    }
}

@MainActor
enum FieldWidth {
    /// After AppKit has given the editor its new frame.
    static func follow() {
        RunLoop.main.perform {
            for window in NSApp.windows {
                guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                      let area = editor.textContainer else { continue }
                area.widthTracksTextView = true
                area.size = NSSize(width: editor.bounds.width - 2 * editor.textContainerInset.width, height: area.size.height)
            }
        }
    }
}

/// "@comments" at the start of the box looks like a command, not a word: a tinted chip drawn
/// exactly over the typed text (2026-10-04). A TextField cannot style part of its text, so the
/// chip covers it; clicks go through to the field, so the word still deletes like text.
struct CommandToken: View {
    let draft: String

    var body: some View {
        let token = ClaudeChat.commentsToken
        if draft.hasPrefix(token), draft.dropFirst(token.count).first.map(\.isWhitespace) ?? true {
            // Same font and weight as the field: the chip's word sits on the typed one.
            Text(token).font(Theme.sans(13)).foregroundStyle(Theme.accentInk)
                .fixedSize()
                .padding(.leading, 4).padding(.trailing, 2.5)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.canvas)
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.accentSoft)
                }
                .offset(x: -4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The conversation itself. Its own view: a streamed word redraws only this, not the box you
/// type in, and a typed letter does not group and diff every message again (2026-10-02).
/// A long chat shows its newest part only: 700 messages took 170 ms to lay out, each time the
/// panel opened or a tab switch moved it (2026-10-02).
struct ChatRows: View {
    var chat: ClaudeChat
    static let page = 40
    /// Items in the first frame. The rest of the page follows a moment later, above the fold,
    /// while the chat still sits at the bottom (2026-10-06: a switch drew 40 items, ~100 ms, before
    /// anything showed). Loading on scroll-up instead made the view jump: SwiftUI keeps the top.
    nonisolated static let first = 12
    @Environment(\.chatLive) private var live
    /// What the chat showed when it went out of sight. While set, the body does not read
    /// `chat.messages`, so a streamed word does not redraw this copy (2026-10-04).
    @State private var frozen: [ChatMessage]?

    var body: some View {
        let _ = Perf.body("ChatRows")
        let messages = live ? chat.messages : frozen ?? chat.messages
        ChatTranscript(messages: messages, running: chat.running, mood: chat.mood)
            .onAppear { if !live { frozen = chat.messages } }
            .onChange(of: live) { _, on in frozen = on ? nil : chat.messages }
    }
}

/// The messages of a chat as the Takes panel draws them: bubbles, replies, folded tool steps and
/// the working mascot. Takes' own chat and the Connections board's Muse both draw with it.
struct ChatTranscript: View {
    let messages: [ChatMessage]
    let running: Bool
    var mood: LiveMascot.Mood = .thinking
    var frozen = false
    @State private var limit = ChatRows.first
    /// The first item shown once the page is in. A new line adds below it and nothing drops off the
    /// top, until three pages show; then the page starts again from the newest. Dropping one item
    /// at the top for each new line laid the whole page out again (2026-11-06).
    @State private var top: UUID?

    var body: some View {
        let all = ChatItem.group(messages)
        let items = all[Self.start(all, limit: frozen ? ChatRows.page : limit, top: top)...]
        VStack(alignment: .leading, spacing: 10) {
            if all.count > items.count {
                Button { limit += ChatRows.page * 3 } label: {
                    Label("Show earlier messages", systemImage: "arrow.up")
                        .font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.hover, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .frame(maxWidth: .infinity)
            }
            let list = Array(items)
            ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                Group {
                    switch item {
                    case .message(let m): ChatBubble(message: m).equatable()
                    case .tools(let t):
                        StepTimeline(tools: t, active: running && i == list.count - 1,
                                     end: i + 1 < list.count ? Self.start(list[i + 1]) : nil)
                    }
                }
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
            // The mascot stays under the steps while Takes works (2026-12-23). A reply that streams in shows it by itself.
            if running, messages.last.map({ $0.role != .claude || $0.done }) ?? true {
                Working(mood: mood).transition(.opacity)
            }
        }
        .animation(Theme.motion, value: messages.count)
        .task {
            guard !frozen, limit < ChatRows.page else { return }
            try? await Task.sleep(for: .milliseconds(60))
            limit = max(limit, ChatRows.page)
            top = Self.anchor(messages, limit: limit)
        }
        .onChange(of: messages.count) { _, _ in
            let all = ChatItem.group(messages)
            if Self.start(all, limit: limit, top: top) == max(0, all.count - limit) { top = Self.anchor(messages, limit: limit) }
        }
    }

    /// Where the shown items start: the newest `limit`, or from `top` while that is at most three pages up.
    static func start(_ all: [ChatItem], limit: Int, top: UUID?) -> Int {
        let start = max(0, all.count - limit)
        guard let top else { return start }
        let lowest = max(0, all.count - ChatRows.page * 3)
        guard lowest < start, let i = all[lowest..<start].firstIndex(where: { $0.id == top }) else { return start }
        return i
    }

    static func anchor(_ messages: [ChatMessage], limit: Int) -> UUID? {
        ChatItem.group(messages).suffix(limit).first?.id
    }
}

extension ChatTranscript {
    /// When an item came in: the end of the timeline above it.
    static func start(_ item: ChatItem) -> Date? {
        switch item {
        case .message(let m): m.at
        case .tools(let t): t.first?.at
        }
    }
}

// A plain key, not @Entry: build.sh builds with the Command Line Tools, which have no
// SwiftUI macro plugin (2026-10-02).
/// The pill on the stage says what this chat made. With the chat on screen 2 s (Takes in front),
/// The user saw it here, so the pill goes; before, he had to close it by hand (2026-10-04).
/// Its own view: the panel does not redraw when a notice comes or goes.
private struct SeenNotices: View {
    @Environment(AppModel.self) var app
    @Environment(\.chatLive) private var live
    let session: URL

    var body: some View {
        let s = session.standardizedFileURL
        let waiting = live && app.notices.contains { $0.session == s }
        Color.clear
            .task(id: waiting) {
                guard waiting else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                    if NSApp.isActive { app.seen(s); return }
                }
            }
    }
}

private struct ChatLiveKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// False for the docked chat's copy out of sight: it keeps what it showed and skips streamed words.
    var chatLive: Bool {
        get { self[ChatLiveKey.self] }
        set { self[ChatLiveKey.self] = newValue }
    }
}

/// The Comments panel's two chats: finding posts and posting. Each can run while the other does.
private struct LaneSwitch: View {
    var hub: ChatHub
    var find: ClaudeChat
    var post: ClaudeChat

    var body: some View {
        HStack(spacing: 4) {
            lane("find", "Finding", find)
            lane("post", "Posting", post)
        }
    }

    private func lane(_ id: String, _ title: String, _ chat: ClaudeChat) -> some View {
        Button { hub.commentsLane = id } label: {
            HStack(spacing: 4) {
                if chat.running { ProgressView().controlSize(.mini) }
                Text(title).font(Theme.sans(11.5, hub.commentsLane == id ? .semibold : .regular))
            }
            .foregroundStyle(hub.commentsLane == id ? Theme.ink : Theme.muted)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(hub.commentsLane == id ? Theme.canvas : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .help(id == "find" ? "The chat that finds posts and drafts comments" : "The chat that posts your approved comments")
    }
}

/// The history popover: past conversations, newest first. A click reopens one.
private struct ChatHistory: View {
    var chat: ClaudeChat
    let close: () -> Void
    @State private var items: [PastChat] = []
    @State private var hover: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Past conversations").font(Theme.sans(11.5, .semibold)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            if items.isEmpty {
                Text("None yet. \"New conversation\" keeps the old one here.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 14).padding(.bottom, 14)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(items) { row($0) }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 320)
        .onAppear { items = chat.past() }
    }

    private func row(_ p: PastChat) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title).font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(detail(p)).font(Theme.sans(11)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 4)
            if hover == p.file {
                Button {
                    chat.forget(p)
                    withAnimation(Theme.motion) { items.removeAll { $0.file == p.file } }
                } label: {
                    Image(systemName: "trash").font(.system(size: 11, weight: .medium)).frame(width: 22, height: 22)
                }
                .buttonStyle(IconButtonStyle())
                .help("Delete this conversation")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(hover == p.file ? Theme.canvas : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { hover = $0 ? p.file : (hover == p.file ? nil : hover) }
        .onTapGesture { chat.resume(p); close() }
        .disabled(chat.running)
    }

    private func detail(_ p: PastChat) -> String {
        let n = "\(p.count) message\(p.count == 1 ? "" : "s")"
        guard let d = p.date else { return n }
        return "\(d.formatted(.relative(presentation: .named))) · \(n)"
    }
}

/// Equatable: while a reply streams in, only the message that changed is drawn again, not every
/// message above it (2026-10-02).
private struct ChatBubble: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.message == rhs.message }

    @Environment(\.chatFrozen) private var frozen
    let message: ChatMessage

    var body: some View {
        content.help(message.at.map(Self.when) ?? "")
    }

    /// "Today, 10:29 PM", "Yesterday, 5:35 PM", "Oct 1, 2026 at 5:35 PM".
    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
    static func when(_ d: Date) -> String { format.string(from: d) }

    @ViewBuilder private var content: some View {
        switch message.role {
        case .user:
            // Files sent with the message (ChatAttach) show as cards under its text.
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array(ChatRefs.pieces(CopilotAsk.shown(message.text)).enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .text(let t):
                        HStack {
                            Spacer(minLength: 48)
                            Text(Mentions.styled(t, tokens: Mentions.tokens(in: message.text))).font(Theme.sans(13)).foregroundStyle(Theme.paper)
                                .textSelection(.enabled)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Theme.ink, in: RoundedRectangle(cornerRadius: 14))
                        }
                    case .file(let url):
                        if frozen { Text(url.lastPathComponent).font(Theme.body) }
                        else { FileRefCard(url: url).frame(maxWidth: 220) }
                    case .post(let url):
                        if frozen { Text(url.lastPathComponent).font(Theme.body) }
                        else { PostRefCard(url: url).frame(maxWidth: 260) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .claude:
            ChatReply(text: message.text)
        case .tool where message.isJobNote:
            JobNoteLine(text: message.text)
        case .tool where message.isActionNote:
            ActionNoteLine(message: message)
        case .tool:
            StepTimeline(tools: [message], active: false, end: nil)
        case .error:
            Text(message.text).font(Theme.sans(12.5)).foregroundStyle(Theme.accentInk)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A job ended (Jobs.swift): a line of its own in the conversation, in the panel's quiet ink.
private struct JobNoteLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: text.hasSuffix(" is done") ? "checkmark.circle" : "exclamationmark.circle")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
                .frame(width: 12, height: 12)
            Text(text).font(Theme.sans(12, .medium)).foregroundStyle(Theme.muted)
                .lineLimit(2)
        }
    }
}

/// Something the user did on a board (ClaudeChat.action): a line of its own in the quiet ink,
/// with a small spinner while it runs and a mark when it did not work.
struct ActionNoteLine: View {
    let message: ChatMessage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                if !message.done {
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                } else {
                    Image(systemName: message.failed == true ? "exclamationmark.circle" : "smallcircle.filled.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(message.failed == true ? Theme.warn : Theme.faint)
                }
            }
            .frame(width: 12, height: 12)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(message.text).font(Theme.sans(12, .medium)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The mascot and three dots while Takes thinks (layer animations: Motion.swift).
private struct Working: View {
    var mood: LiveMascot.Mood = .thinking
    var body: some View {
        HStack(spacing: 8) {
            LiveMascot(mood: mood, size: 30)
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    LayerPulse(color: Theme.faint, delay: Double(i) * 0.18).frame(width: 5, height: 5)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Presses in a little.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Theme.motion, value: configuration.isPressed)
    }
}


/// Whether the Mac has a network path. A chat that lost its connection waits for one.
enum Online {
    private static let monitor: NWPathMonitor = {
        let m = NWPathMonitor()
        m.start(queue: DispatchQueue(label: "takes.online"))
        return m
    }()

    /// Returns at once when online; else when the network comes back.
    static func wait() async {
        while monitor.currentPath.status != .satisfied {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(3))
        }
    }
}

/// The look of `IconButtonStyle` for a Takes menu's label: the menu button itself is plain (2026-10-11).
private struct IconHover: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .foregroundStyle(hover ? Theme.ink : Theme.muted)
            .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Theme.hover : .clear))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(Theme.motion, value: hover)
    }
}
