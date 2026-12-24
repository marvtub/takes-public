import Combine
import Foundation
import SwiftUI
import UIKit

/// What the app knows: where the Mac is, whether Face ID unlocked it, the sessions, the live
/// stream and the uploads.
@MainActor
final class Model: ObservableObject {
    enum Phase: Equatable { case pairing, locked, open }

    @Published var phase: Phase
    /// Face ID opened the app once this run. The relock then covers the screens instead of
    /// replacing them, so the user comes back to the same video and scroll place (2026-10-08).
    @Published private(set) var opened = false
    @Published var sessions: [Session] = []
    @Published var error: String?
    /// The Mac answers. Back online, the changes that waited go out (Outbox).
    @Published var connected = false {
        didSet { if connected && !oldValue { Task { await outbox.flush() } } }
    }
    /// The chat on screen, kept live by the event stream. Its own object: a streaming reply
    /// redraws the chat, not every screen that reads the model.
    let live = LiveChat()
    /// A session whose render just ended.
    let jobEnded = PassthroughSubject<String, Never>()
    var chat: Chat? { live.chat }
    var chatID: String? {
        get { live.id }
        set { if live.id != newValue { live.id = newValue } }
    }
    /// The Mac's Performance chat is updating the numbers.
    @Published var performanceRunning = false
    @Published var performanceTick = 0
    /// Takes works on the Styles board's chat; the tick moves when a run ends, so Styles reloads.
    @Published var stylesRunning = false
    @Published var stylesTick = 0
    /// Goes up when the Mac's comment suggestions change: the Comments tab reloads.
    @Published var copilotTick = 0
    /// A new build of this app waits on the Mac; Update installs it (the Mac ends and reopens the app).
    @Published var update: AppUpdate?
    @Published var updating = false
    private var updates: Task<Void, Never>?
    let uploads = Uploads()
    /// Changes made while the Mac was away, until it has them.
    let outbox: Outbox

    @AppStorage("server") var server = ""
    /// A new pairing never inherits an older pairing's queued content (2026-11-12).
    private var pairingID = UserDefaults.standard.string(forKey: "outboxPairingID")
    private var pairAttempt = UUID()
    var outboxOwner: String? { pairingID.map { $0 + "|" + server } }
    private(set) var token: String?
    private var stream: Task<Void, Never>?
    private var probe: Task<Void, Never>?
    private var leftAt: Date?
    /// Face ID again after this long away.
    static let relock: TimeInterval = 5 * 60

    /// Built once per server and token: rows ask for it to make every picture URL.
    var api: API {
        let key = server + "|" + (token ?? "") + "|\(renamed.count)"
        if let apiCache, apiCache.key == key { return apiCache.api }
        var a = API(base: URL(string: server) ?? URL(string: "https://invalid")!, token: token)
        a.renamed = renamed
        apiCache = (key, a)
        return a
    }
    private var apiCache: (key: String, api: API)?

    /// A video started offline has a phone id ("phone/…") until the Mac makes it; then this maps
    /// the phone id to the Mac's, so screens that still hold the phone id reach the right session.
    private(set) var renamed: [String: String] = (UserDefaults.standard.dictionary(forKey: "renamedSessions") as? [String: String]) ?? [:]
    func resolve(_ id: String) -> String { renamed[id] ?? id }

    init(outbox given: Outbox? = nil, outboxDirectory: URL = Outbox.dir) {
        outbox = given ?? Outbox(directory: outboxDirectory)
        // UI tests point the app at a stand-in server.
        if let s = ProcessInfo.processInfo.environment["TAKES_SERVER"] {
            Vault.delete()
            UserDefaults.standard.set(s, forKey: "server")
        }
        phase = Vault.hasToken ? .locked : .pairing
        if phase != .pairing, pairingID == nil {
            pairingID = UUID().uuidString
            UserDefaults.standard.set(pairingID, forKey: "outboxPairingID")
        }
        if phase == .pairing { pairingID = nil }
        uploads.model = self
        outbox.model = self
        outbox.bindingChanged()
        RecorderLeftovers.remove(in: FileManager.default.temporaryDirectory.appending(path: "outbox"))
        // Resume only uploads proven to belong to this pairing.
        uploads.session.getAllTasks { [weak self] tasks in
            Task { @MainActor in self?.uploads.restoreOutbox(tasks) }
        }
        // The list from last time, so the app opens on it while it asks the Mac for a fresh one.
        if phase != .pairing { sessions = withLocal(Cache.load([Session].self, "sessions") ?? []) }
    }

#if DEBUG
    /// Opens only the delivery lane for an app-target test; no keychain or network setup.
    func prepareOutboxTest(owner: String = UUID().uuidString) {
        pairingID = owner
        outbox.bindingChanged()
        token = "test"
        phase = .open
        outbox.inFlight([])
        connected = true
    }
#endif

    // MARK: Pair and unlock

    /// A code opened from the iPhone's Camera, until you say yes (PairView).
    @Published var invited: PairLink?

    func opened(by url: URL) {
        guard let link = PairLink.read(url.absoluteString) else { return }
        guard phase == .pairing else { toast = "This iPhone is connected to a Mac already. Forget it in Settings first."; return }
        error = nil
        invited = link
    }

    /// `link`: the code from the Mac, which needs no Allow click there. Nil: the typed address.
    func pair(_ link: PairLink? = nil) async {
        let attempt = UUID()
        pairAttempt = attempt
        if let link { server = link.server }
        else if let whole = ServerAddress.url(server)?.absoluteString, whole != server { server = whole }
        let address = server
        func current() -> Bool { pairAttempt == attempt && server == address && !Task.isCancelled }
        error = nil
        guard let serverURL = ServerAddress.url(address) else {
            error = "Enter a valid Mac address."
            return
        }
        let pairingAPI = API(base: serverURL, token: nil)
        do {
            try await pairingAPI.ping()
        } catch {
            guard current() else { return }
            self.error = PairProblem.say(error)
            return
        }
        guard current() else { return }
        do {
            let t = try await pairingAPI.pair(name: UIDevice.current.name, key: link?.key)
            guard current() else { return }
            invited = nil
            try Vault.save(t)
            pairingID = UUID().uuidString
            UserDefaults.standard.set(pairingID, forKey: "outboxPairingID")
            outbox.bindingChanged()
            token = t
            phase = .open
            opened = true
            // The live stream first: it does not wait for the list and the outbox.
            listen()
            await refresh()
        } catch {
            guard current() else { return }
            self.error = PairProblem.say(error)
        }
    }

    func unlock() async {
        guard phase == .locked else { return }
        guard let t = await Vault.load() else { return }
        token = t
        // Woken in the background while the phone was locked, the saved list could not be read.
        if sessions.isEmpty { sessions = withLocal(Cache.load([Session].self, "sessions") ?? []) }
        phase = .open
        opened = true
        listen()
        await refresh()
    }

    func unpair() {
        // Tell the Mac too, so this phone's key stops working there (2026-12-22). No answer: it goes here all the same.
        if token != nil {
            let r = api.request("/api/unpair", method: "POST", json: [String: String]())
            Task.detached { _ = try? await URLSession.shared.data(for: r) }
        }
        pairAttempt = UUID()
        pairingID = nil
        UserDefaults.standard.removeObject(forKey: "outboxPairingID")
        outbox.bindingChanged()
        connected = false
        Vault.delete()
        Cache.clear()
        ImageCache.shared.clear()
        UserDefaults.standard.removeObject(forKey: "prefetchedAt")
        token = nil
        stream?.cancel()
        sessions = []
        live.jobs = [:]
        opened = false
        phase = .pairing
    }

    func scene(_ p: ScenePhase) {
        switch p {
        case .background:
            leftAt = Date()
        case .active:
            if phase == .open, let leftAt, -leftAt.timeIntervalSinceNow > Self.relock {
                token = nil
                stream?.cancel()
                // Screens under the lock stay, but ask nothing: no token. Unlock connects again,
                // and each open screen reloads then.
                connected = false
                phase = .locked
            } else if phase == .open, leftAt != nil {
                // Only after real time away: Control Center and Face ID also make the app active.
                listen()
                Task { await refresh() }
                // The stream does not replay what happened while away: a reply that finished
                // would say "working" until the next beat.
                if let id = chatID { Task { await loadChat(id) } }
            }
            leftAt = nil
        default: break
        }
    }

    // MARK: Data

    func refresh() async {
        let attempt = pairAttempt, address = server, identity = outboxOwner
        func current() -> Bool { attempt == pairAttempt && address == server && identity == outboxOwner }
        do {
            let fresh = try await api.sessions()
            guard current() else { return }
            Task.detached { Cache.save(fresh, "sessions") }
            let all = withLocal(fresh)
            if all != sessions {
                sessions = all
            }
            if !connected { connected = true }
            if error != nil { error = nil }
            await outbox.flush()
            guard current() else { return }
            Task { await prefetch() }
        } catch let e as APIError where e.status == 401 {
            guard current() else { return }
            unpair()
            if phase == .pairing { error = "The Mac forgot this phone. Pair it again." }
        } catch {
            guard current() else { return }
            connected = false
            self.error = error.localizedDescription
        }
    }

    /// The Mac installed this copy (ios/install.sh). One from TestFlight or the App Store carries no
    /// profile: Apple updates it, and an own update button there breaks rule 2.5.2 (2026-12-22).
    static let fromTheMac: Bool = {
        #if targetEnvironment(simulator)
        true
        #else
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil
        #endif
    }()

    /// Asks the Mac whether a new build of this app waits. An older Mac Takes answers 404: nothing.
    func checkUpdate() async {
        guard phase == .open, Self.fromTheMac, let u = try? await api.appUpdate() else { return }
        let next = u.stamp == nil && u.renew == nil ? nil : u
        if next != update { update = next }
        if updating, u.installing != true { updating = false }
    }

    /// The Mac installs the build, which ends this app; it opens again on the new one.
    func installUpdate() async {
        guard !updating else { return }
        updating = true
        do { update = try await api.installUpdate() } catch {
            updating = false
            update?.error = error.localizedDescription
        }
    }

    /// The Mac's event stream: chat changes and notices. Reconnects when it drops.
    func listen() {
        updates?.cancel()
        updates = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkUpdate()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        // A failed change can mark the Mac away while the stream still runs: ask it now and then.
        probe?.cancel()
        probe = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, !self.connected, self.phase == .open else { continue }
                if (try? await self.api.ping()) != nil { self.connected = true }
            }
        }
        stream?.cancel()
        stream = Task { [weak self] in
            var wait: UInt64 = 1
            while !Task.isCancelled {
                guard let self, let r = Optional(self.api.request("/api/events")) else { return }
                do {
                    var req = r
                    // The Mac sends a beat every 20 s: two missed means it is gone.
                    req.timeoutInterval = 45
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    if !self.connected { self.connected = true }
                    wait = 1
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: "),
                              let ev = try? API.decoder.decode(LiveEvent.self, from: Data(line.dropFirst(6).utf8)) else { continue }
                        self.apply(ev)
                    }
                } catch {
                    if Task.isCancelled { return }
                    if self.connected { self.connected = false }
                }
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                wait = min(wait * 2, 20)
            }
        }
    }

    private func apply(_ ev: LiveEvent) {
        switch ev.type {
        case "chat":
            guard let id = ev.id else { return }
            if id == "board:styles", let r = ev.running {
                if stylesRunning && !r { stylesTick += 1 }
                if stylesRunning != r { stylesRunning = r }
            }
            if id == "board:performance", let r = ev.running {
                // A finished update: the performance tab loads the new numbers.
                if performanceRunning && !r { performanceTick += 1 }
                if performanceRunning != r { performanceRunning = r }
            }
            // Events come up to 2.5 times a second per chat: write only what changed, so the
            // list does not redraw (and re-sort) on every tick.
            if let i = sessions.firstIndex(where: { $0.id == id }) {
                var s = sessions[i]
                let running = ev.running ?? false
                if running && !s.running { s.updated = Date() }
                s.running = running
                s.unread = ev.unread ?? false
                if s != sessions[i] { sessions[i] = s }
            }
            guard id == chatID, var c = live.chat else { return }
            c.running = ev.running ?? c.running
            if let ctx = ev.context { c.context = ctx }
            // The list of waiting messages stayed old until the chat was opened again (2026-12-22).
            if let q = ev.queued { c.queued = q }
            if let cut = ev.cutOff { c.cutOff = cut }
            if let r = ev.reconnecting { c.reconnecting = r }
            for m in ev.tail ?? [] {
                if let i = c.messages.lastIndex(where: { $0.id == m.id }) {
                    if c.messages[i] != m { c.messages[i] = m }
                } else {
                    // The Mac's copy of a message the phone already shows: it takes the phone's place.
                    if m.role == .user, !sending.isEmpty,
                       let i = c.messages.firstIndex(where: { sending.contains($0.id) && $0.text == m.text })
                           ?? c.messages.firstIndex(where: { sending.contains($0.id) }) {
                        sending.remove(c.messages[i].id)
                        c.messages.remove(at: i)
                    }
                    c.messages.append(m)
                }
            }
            if c != live.chat { live.chat = c }
            // Lost a message on the way: fetch all of it, once.
            if let n = ev.count, n != c.messages.count, !loadingChat.contains(id) {
                loadingChat.insert(id)
                Task { await self.loadChat(id); self.loadingChat.remove(id) }
            }
        case "jobs":
            guard let id = ev.id, let jobs = ev.jobs, live.jobs[id] ?? [] != jobs else { return }
            // One ended: its file is there now, and the session on screen loads it.
            let ended = (live.jobs[id] ?? []).contains { old in old.running && !jobs.contains { $0.id == old.id && $0.running } }
            live.jobs[id] = jobs
            if ended { jobEnded.send(id) }
        case "beat":
            // Every 20 s: a chat on screen that says Claude works asks the Mac again. The Mac
            // settles a run whose process is gone, so "working" cannot stay for good (2026-10-03).
            if let id = chatID, live.chat?.running == true, !loadingChat.contains(id) {
                loadingChat.insert(id)
                Task { await self.loadChat(id); self.loadingChat.remove(id) }
            }
        case "view":
            let on = ev.public_view ?? false
            guard on != publicView else { return }
            UserDefaults.standard.set(on, forKey: Features.publicViewKey)
            publicView = on
            // The Mac lists other plugin screens now.
            Task { await self.loadPlugins() }
        case "copilot":
            copilotTick += 1
        case "notices":
            let paths = Set(ev.paths ?? [])
            var next = sessions
            for i in next.indices {
                next[i].notice = paths.contains { $0.contains("/" + next[i].id + "/") || $0.hasSuffix("/" + next[i].id) }
            }
            if next != sessions { sessions = next }
        default: break
        }
    }

    private var loadingChat: Set<String> = []

    func loadChat(_ id: String) async {
        guard let c = try? await api.chat(id) else { return }
        if chatID == id, live.chat != c { live.chat = c }
    }

    /// The session on screen: its chat goes live. `read` tells the Mac it was seen; a background
    /// reload passes false.
    func open(_ id: String, chat c: Chat, read: Bool = true) {
        let id = resolve(id)
        let streaming = live.id == id && live.chat?.running == true
        chatID = id
        // A reload must not swap a streaming reply for an older copy. One that says Claude is done
        // always wins: else a missed "done" kept the chat working for good (2026-10-03).
        if live.chat != c && !(streaming && !read && c.running) { live.chat = c }
        guard read else { return }
        if let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].unread || sessions[i].notice {
            sessions[i].unread = false
            sessions[i].notice = false
        }
        Task { try? await api.read(id) }
    }

    /// A message to a chat. Without the Mac it waits on the phone and shows in the chat.
    /// `from` names the screen it was sent from and `voice` says it was dictated: the Mac tells
    /// Claude, so it knows what the user is looking at and reads past transcription slips.
    /// `tokens`: the text says "@comments" when the open comments should go with it (the chat box).
    /// Without it the Mac adds them to every message, as before 2026-10-05.
    /// `mentions`: the ids of the styles, effects and skills picked with @ (MentionItem).
    func say(_ text: String, in id: String, from: String? = nil, voice: Bool = false, tokens: Bool = false, mentions: [String] = []) async -> Bool {
        let owner = outboxOwner, attempt = pairAttempt
        var json: [String: Any] = ["text": text]
        if let from { json["from"] = from }
        if voice { json["voice"] = "1" }
        if tokens { json["tokens"] = "1" }
        if !mentions.isEmpty { json["mentions"] = mentions.joined(separator: "\n") }
        let op = Outbox.Op(.say, session: id, path: "/api/chat", query: ["id": id], json: json)
        // The message shows at once, never after the Mac answers: on a weak link that took up to
        // 12 s and it looked lost, so the user sent it again (2026-11-02). The Mac's copy replaces it
        // (2026-10-08). While Claude works the Mac holds it back until the run ends: it shows as
        // queued then, as the Mac's chat shows it.
        var queuedHere = false
        if chatID == id, var c = live.chat {
            if c.running {
                c.queued = (c.queued ?? []) + [text]
                queuedHere = true
            } else {
                c.messages.append(Self.waitingMessage(op))
                sending.insert(op.id)
            }
            live.chat = c
        }
        defer { sending.remove(op.id) }
        do {
            switch try await outbox.send(op) {
            case .now:
                if chatID == id, var c = live.chat, !c.running, !queuedHere {
                    c.running = true
                    live.chat = c
                }
            case .queued(let o):
                if chatID == id, !queuedHere, var c = live.chat, !c.messages.contains(where: { $0.id == o.id }) {
                    c.messages.append(Self.waitingMessage(o))
                    live.chat = c
                }
            }
            // Then the Mac's own state: the message may have queued, or the run may have ended
            // before this answer came, and no event would correct a "working" set here (2026-10-03).
            if chatID == id { await loadChat(id) }
            return true
        } catch {
            guard owner == outboxOwner, attempt == pairAttempt else { return false }
            // Never back into the text box (asked for every week until 2026-11-02): the message
            // waits in the outbox. A weak link's error (a 5xx, a lost answer) goes again on its
            // own; a real no from the Mac waits with Send again in the list of waiting changes.
            let e = error as? APIError
            let passing = e.map { $0.status == 0 || $0.status == 401 || $0.status == 408 || $0.status == 429 || $0.status >= 500 } ?? true
            guard outbox.keep(op, refused: passing ? nil : e?.message) else {
                if chatID == id, var c = live.chat {
                    if queuedHere, let i = c.queued?.lastIndex(of: text) { c.queued?.remove(at: i) }
                    c.messages.removeAll { $0.id == op.id }
                    live.chat = c
                }
                return false
            }
            if chatID == id, var c = live.chat {
                if queuedHere, let i = c.queued?.lastIndex(of: text) { c.queued?.remove(at: i) }
                if !c.messages.contains(where: { $0.id == op.id }) { c.messages.append(Self.waitingMessage(op)) }
                live.chat = c
            }
            if !passing { self.error = e?.message ?? error.localizedDescription }
            return true
        }
    }
    /// Messages shown before the Mac has them (`say`).
    private var sending: Set<UUID> = []

    // MARK: Changes (they wait on the phone when the Mac is away)

    /// Saves the script or the post. Throws when the Mac said no (it changed there meanwhile).
    /// `platform`: whose post (linkedin, x, youtube, vertical). LinkedIn when left out.
    func save(_ what: String, _ id: String, text: String, base: String, platform: String? = nil) async throws {
        var query = ["id": id]
        if let platform, platform != "linkedin" { query["platform"] = platform }
        let op = Outbox.Op(what == "script" ? .script : .post, session: id, path: "/api/" + what, query: query,
                           json: ["text": text, "base": base])
        _ = try await outbox.send(op)
    }

    /// A side post's title, text or status. `side`: the side's id.
    func sideSave(_ id: String, side: String, _ body: [String: String]) async throws {
        _ = try await outbox.send(Outbox.Op(.side, session: id, path: "/api/side", query: ["id": id, "side": side], json: body))
    }

    func postDraft(_ id: String, _ body: [String: String]) async throws {
        _ = try await outbox.send(Outbox.Op(.postDraft, session: id, path: "/api/post/draft", query: ["id": id], json: body))
    }

    /// Shows at once; the outbox brings it to the Mac.
    func archive(_ id: String, _ on: Bool) async {
        let previous = sessions.first(where: { $0.id == id })?.archived
        if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i].archived = on }
        do {
            _ = try await outbox.send(Outbox.Op(.archive, session: id, path: "/api/archive", query: ["id": id, "on": on ? "1" : "0"]))
        } catch {
            if let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].archived == on {
                sessions[i].archived = previous ?? false
            }
        }
    }

    func keeper(_ id: String, take: Int) async -> Bool {
        do {
            _ = try await outbox.send(Outbox.Op(.keeper, session: id, path: "/api/keeper", query: ["id": id, "take": String(take)]))
            return true
        } catch {
            return false
        }
    }

    /// Makes the thumbnail the cover of one platform's post (the Mac puts it on the video's first frame).
    func cover(_ path: String, platform: String = "linkedin") async throws {
        _ = try await outbox.send(Outbox.Op(.cover, session: "", path: "/api/cover", query: ["path": path, "platform": platform]))
    }

    /// A decision on a comment draft (approve, decline, skip, feedback, posted …).
    func decide(_ id: String, _ action: String, _ extra: [String: Any] = [:]) async throws {
        var body = extra
        body["id"] = id
        body["action"] = action
        _ = try await outbox.send(Outbox.Op(.decide, session: id, path: "/api/copilot", json: body))
    }

    /// A comment on the script or the post (quote: the words it is about).
    func comment(_ id: String, file: String, quote: String?, text: String) async -> Comment? {
        var body = ["file": file, "text": text]
        if let quote { body["quote"] = quote }
        return await comment(id, body)
    }

    /// A comment on a video (a moment or a range) or a picture, with an area or the whole frame.
    func comment(_ id: String, media file: String, start: Double?, end: Double?, rect: CGRect?, text: String) async -> Comment? {
        var body: [String: Any] = ["file": file, "text": text]
        if let start { body["start"] = start }
        if let end { body["end"] = end }
        if let rect { body["rect"] = [rect.minX, rect.minY, rect.width, rect.height].map(Double.init) }
        return await comment(id, body)
    }

    /// A comment on carousel slide `slide` (from 1), on an area or the whole slide. The Mac draws the
    /// slide for `place`, the post it shows on, for the comment's frame PNG.
    func comment(_ id: String, slide: Int, rect: CGRect?, place: SlidePlace, text: String) async -> Comment? {
        var body: [String: Any] = ["file": "posts/carousel.json", "slide": slide, "place": place.rawValue, "text": text]
        if let rect { body["rect"] = [rect.minX, rect.minY, rect.width, rect.height].map(Double.init) }
        return await comment(id, body)
    }

    /// Feedback on a storyboard shot.
    func comment(_ id: String, shot: String, text: String) async -> Comment? {
        await comment(id, ["file": "storyboard/storyboard.json", "shot": shot, "text": text])
    }

    private func comment(_ id: String, _ body: [String: Any]) async -> Comment? {
        switch try? await outbox.send(Outbox.Op(.comment, session: id, path: "/api/comments", query: ["id": id], json: body)) {
        case .now(let data)?: return try? API.decoder.decode(Comment.self, from: data)
        case .queued(let o)?: return Self.waitingComment(o)
        case nil: return nil
        }
    }

    func reply(_ id: String, comment: String, text: String) async -> Bool {
        do {
            _ = try await outbox.send(Outbox.Op(.reply, session: id, path: "/api/comments/reply", query: ["id": id],
                                                json: ["id": comment, "text": text]))
            return true
        } catch {
            return false
        }
    }

    func resolve(_ id: String, comment: String, _ resolved: Bool) async -> Bool {
        do {
            _ = try await outbox.send(Outbox.Op(.resolve, session: id, path: "/api/comments/reply", query: ["id": id],
                                                json: ["id": comment, "resolved": resolved ? "true" : "false"]))
            return true
        } catch {
            return false
        }
    }

    // MARK: Actions that need the Mac now (2026-10-09)

    /// A short line at the foot of the screen, as the Mac's toasts.
    @Published var toast: String?
    /// Every project on the Mac, empty ones too: where a session can move.
    @Published var projects: [String] = []

    /// The Mac's plugin screens for this phone (GET /api/plugins). Only Plan from the public copy.
    @Published var plugins: [PluginInfo] = []
    /// The Mac's Public view (2026-10-22): the phone hides the admin screens as the Mac does.
    @Published var publicView = Features.publicView

    func loadPlugins() async {
        guard let d = try? await act("/api/plugins", [:], nil, method: "GET"),
              let p = try? API.decoder.decode([PluginInfo].self, from: d) else { return }
        QuickAction.offer(p)
        if p != plugins { plugins = p }
    }

    func loadProjects() async {
        if let p = try? await api.projects(), p != projects { projects = p }
    }

    /// Trash, rename, move, clean voice: these change folders, so they never wait offline.
    /// Returns the Mac's answer, or throws with what to tell the user.
    @discardableResult
    func act(_ path: String, _ query: [String: String] = [:], _ json: [String: Any]? = nil, method: String = "POST",
             wait: TimeInterval? = nil) async throws -> Data {
        guard connected else { throw APIError(status: 0, message: "The Mac is away. Try again when it answers.") }
        var q = query
        if let id = q["id"] { q["id"] = resolve(id) }
        do {
            var r = api.request(path, q, method: method, json: json ?? (method == "POST" ? [:] : nil))
            if let wait { r.timeoutInterval = wait }
            return try await api.raw(r)
        } catch let e as APIError {
            throw e
        } catch {
            connected = false
            throw APIError(status: 0, message: "The Mac did not answer. Try again.")
        }
    }

    /// The same, for a caller that shows the error itself: nil when it worked.
    func tryAct(_ path: String, _ query: [String: String] = [:], _ json: [String: Any]? = nil) async -> String? {
        do { try await act(path, query, json); return nil } catch { return error.localizedDescription }
    }

    /// A session got a new folder (renamed, moved): screens that hold the old id reach the new one.
    func moved(_ old: String, to real: Session) {
        let old = resolve(old)
        renamed[old] = real.id
        for (k, v) in renamed where v == old { renamed[k] = real.id }
        UserDefaults.standard.set(renamed, forKey: "renamedSessions")
        sessions.removeAll { $0.id == real.id }
        if let i = sessions.firstIndex(where: { $0.id == old }) { sessions[i] = real } else { sessions.insert(real, at: 0) }
        if chatID == old { chatID = real.id }
    }

    /// The session went to the Trash on the Mac.
    func gone(_ id: String) {
        let id = resolve(id)
        sessions.removeAll { $0.id == id }
        if chatID == id { chatID = nil }
    }

    func scriptDraft(_ id: String, _ body: [String: String]) async throws {
        _ = try await outbox.send(Outbox.Op(.scriptDraft, session: id, path: "/api/script/draft", query: ["id": id], json: body))
    }

    func postDraft(_ id: String, platform: String, _ body: [String: String]) async throws {
        var q = ["id": id]
        if platform != "linkedin" { q["platform"] = platform }
        _ = try await outbox.send(Outbox.Op(.postDraft, session: id, path: "/api/post/draft", query: q, json: body))
    }

    // MARK: New videos

    /// A new, empty video. Without the Mac it starts on the phone: it shows in the list, and
    /// everything done in it waits; the Mac makes it first when it is back, then the rest follows.
    func newVideo(project: String) async throws -> Session {
        if connected, let s = try? await api.newSession(project: project, title: "", idea: "") { return s }
        let id = "phone/" + UUID().uuidString
        var op = Outbox.Op(.newSession, session: id, path: "/api/sessions", json: ["project": project, "title": "", "idea": ""])
        op.created = Date()
        try outbox.add(op)
        let s = Self.localSession(op)
        let d = SessionDetail(session: s, folder: "", script: "", files: [], post: nil,
                              chat: Chat(running: false, messages: []), openComments: 0, profile: nil, storyboard: nil)
        Cache.save(d, "session-" + id)
        return s
    }

    /// The Mac made a video that started on the phone.
    func adopt(_ local: String, as real: Session) {
        renamed[local] = real.id
        UserDefaults.standard.set(renamed, forKey: "renamedSessions")
        if let i = sessions.firstIndex(where: { $0.id == local }) { sessions[i] = real } else { sessions.insert(real, at: 0) }
        if chatID == local { chatID = real.id }
    }

    /// The Mac's list plus the videos that wait on the phone to be made.
    func withLocal(_ list: [Session]) -> [Session] {
        let local = outbox.ops.filter { $0.kind == .newSession }.map(Self.localSession)
        return local.reversed() + list.filter { s in !local.contains { $0.id == s.id } }
    }

    static func localSession(_ op: Outbox.Op) -> Session {
        Session(id: op.session, title: "New video", project: op.string("project") ?? "Inbox", created: op.created,
                updated: op.created, takes: 0, running: false, unread: false, notice: false, published: false, preview: nil)
    }

    // MARK: Reading, with the phone's copy when the Mac is away

    private var prefetched: Date?

    /// Keeps a copy of the newest sessions, their comments, the comment drafts and the numbers,
    /// so they open offline even when the user never opened them on the phone. At most every 10 min.
    /// Starts 5 s after the list arrives, so the video the user taps first does not wait behind it,
    /// and skips a session whose copy is as new as the list says (2026-10-08).
    func prefetch() async {
        if let p = prefetched, -p.timeIntervalSinceNow < 600 { return }
        prefetched = Date()
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        var stamps = (UserDefaults.standard.dictionary(forKey: "prefetchedAt") as? [String: Double]) ?? [:]
        let recent = sessions.filter { !$0.published }.sorted { $0.updated > $1.updated }.prefix(12)
        let api = self.api
        for s in recent where stamps[s.id] != s.updated.timeIntervalSince1970 {
            guard connected, phase == .open else { return }
            let cacheGeneration = CacheWrites.begin()
            // The session and its comments together: one wait, not two. Still one session at a time.
            async let sessionCopy = try? await api.detail(s.id)
            async let commentsCopy = try? await api.comments(s.id)
            guard let d = await sessionCopy else { continue }
            let k = "session-" + s.id
            await CacheWrites.shared.save(d, k, generation: cacheGeneration)
            if let c = await commentsCopy { let k = "comments-" + s.id; Task.detached(priority: .utility) { Cache.save(c, k) } }
            stamps[s.id] = s.updated.timeIntervalSince1970
        }
        let keep = Set(recent.map(\.id))
        UserDefaults.standard.set(stamps.filter { keep.contains($0.key) }, forKey: "prefetchedAt")
        // Comments and Performance: only where those boards show. Both at once.
        guard Features.socialBoards else { return }
        // In order with the screens' own loads: a slow answer to this one replaced a newer copy, and
        // offline the phone showed a comment draft that was changed since (2026-12-22).
        let order = CacheWrites.begin()
        async let copilot = try? await api.copilotData()
        async let performance = try? await api.performanceData()
        if let raw = await copilot { await CacheWrites.shared.saveData(raw, "copilot", generation: order) }
        if let raw = await performance { await CacheWrites.shared.saveData(raw, "performance", generation: order) }
    }

    /// The session's comments: the Mac's, or the last copy, with the waiting changes on top.
    func comments(_ id: String) async -> [Comment]? {
        let key = "comments-" + id
        var list: [Comment]?
        if connected, let c = try? await api.comments(id) {
            list = c
            Task.detached(priority: .utility) { Cache.save(c, key) }
        } else {
            list = Cache.load([Comment].self, key)
        }
        return list.map { patch(comments: $0, in: id) }
    }

    /// A session as the phone shows it: the Mac's copy with the waiting changes on top.
    func patch(_ detail: SessionDetail) -> SessionDetail {
        var d = detail
        let id = resolve(d.session.id)
        for op in outbox.ops where op.session == id && op.refused == nil {
            switch op.kind {
            case .script: if let t = op.string("text") { d.script = t }
            case .post:
                if let t = op.string("text") {
                    if let p = op.query["platform"], let j = d.posts?.firstIndex(where: { $0.platform == p }) { d.posts?[j].text = t }
                    else { d.post?.text = t }
                }
            case .postDraft:
                if op.string("action") == "save", let t = op.string("text") {
                    if let p = op.query["platform"], let j = d.posts?.firstIndex(where: { $0.platform == p }),
                       let i = d.posts?[j].variants?.firstIndex(where: { $0.slug == op.string("slug") }) {
                        d.posts?[j].variants?[i].text = t
                    } else if op.query["platform"] == nil, let i = d.post?.variants?.firstIndex(where: { $0.slug == op.string("slug") }) {
                        d.post?.variants?[i].text = t
                    }
                }
            case .scriptDraft:
                if op.string("action") == "save", let t = op.string("text"),
                   let i = d.scriptVariants?.firstIndex(where: { $0.slug == op.string("slug") }) {
                    d.scriptVariants?[i].text = t
                }
            case .say: d.chat.messages.append(Self.waitingMessage(op))
            case .keeper:
                // The Mac toggles the take's star: so does the phone's copy until it has the change.
                if let n = op.query["take"].flatMap(Int.init) {
                    for i in d.files.indices where d.files[i].take == n { d.files[i].keeper = !(d.files[i].keeper ?? false) }
                }
            case .comment:
                let c = Self.waitingComment(op)
                if let shot = c.shot, let i = d.storyboard?.firstIndex(where: { $0.id == shot }) {
                    d.storyboard?[i].comments.append(c)
                } else {
                    d.openComments += 1
                }
            default: break
            }
        }
        return d
    }

    func patch(comments list: [Comment], in id: String) -> [Comment] {
        var c = list
        let id = resolve(id)
        for op in outbox.ops where op.session == id && op.refused == nil {
            switch op.kind {
            case .comment: c.append(Self.waitingComment(op))
            case .reply:
                if let i = c.firstIndex(where: { $0.id == op.string("id") }) {
                    c[i].replies = (c[i].replies ?? []) + [.init(by: "user", text: op.string("text") ?? "", at: Dates.plain.string(from: op.created))]
                }
            case .resolve:
                if let i = c.firstIndex(where: { $0.id == op.string("id") }) {
                    c[i].status = op.string("resolved") == "true" ? "resolved" : "open"
                }
            default: break
            }
        }
        return c
    }

    /// The comment drafts with the waiting decisions on top.
    func patch(_ copilot: Copilot) -> Copilot {
        var c = copilot
        for op in outbox.ops where op.kind == .decide && op.refused == nil {
            guard let i = c.items.firstIndex(where: { $0.id == op.session }) else { continue }
            switch op.string("action") {
            case "approve": c.items[i].status = "approved"; c.items[i].final = op.string("text") ?? c.items[i].final
            case "feedback": c.items[i].status = "redraft"
            case "decline": c.items[i].status = "declined"
            case "skip": c.items[i].skipped = op.created
            case "unskip": c.items[i].skipped = nil
            case "pullback": c.items[i].status = "review"
            case "posted": c.items[i].status = "posted"
            default: break
            }
        }
        return c
    }

    /// A message or comment that waits for the Mac. Its id is the change's, so screens can mark it.
    static func waitingMessage(_ op: Outbox.Op) -> Message {
        Message(id: op.id, role: .user, text: op.string("text") ?? "", toolID: nil, done: true)
    }

    static func waitingComment(_ op: Outbox.Op) -> Comment {
        let j = op.json
        return Comment(id: "waiting-" + op.id.uuidString, file: j["file"] as? String ?? "", quote: j["quote"] as? String,
                       text: j["text"] as? String ?? "", status: "open", by: "user", at: Dates.plain.string(from: op.created),
                       replies: nil, shot: j["shot"] as? String, start: j["start"] as? Double, end: j["end"] as? Double,
                       rect: j["rect"] as? [Double], slide: j["slide"] as? Int)
    }
}

/// The chat on screen and its session id.
@MainActor
final class LiveChat: ObservableObject {
    @Published var chat: Chat?
    @Published var id: String?
    /// What runs in each session (renders and other long jobs), from the event stream.
    @Published var jobs: [String: [Job]] = [:]
}

// MARK: - Cache

/// The last answer of each screen, kept on the phone, so a screen shows it at once and swaps in
/// the fresh one when the Mac answers. Caches folder (iOS may clear it), files locked with the phone.
enum Cache {
    static let dir = URL.cachesDirectory.appending(path: "mac")
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601  // API.decoder reads it back
        return e
    }()

    static func file(_ key: String) -> URL {
        dir.appending(path: key.replacingOccurrences(of: "/", with: "|") + ".json")
    }

    static func save<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? encoder.encode(value) else { return }
        saveData(data, key)
    }

    static func saveData(_ data: Data, _ key: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: [.atomic, .completeFileProtection])
    }

    static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        loadData(key).flatMap { try? API.decoder.decode(T.self, from: $0) }
    }

    static func loadData(_ key: String) -> Data? { try? Data(contentsOf: file(key)) }

    static func clear() { try? FileManager.default.removeItem(at: dir) }
}

// MARK: - Uploads

/// Files on their way to the Mac. A background URLSession: an upload goes on when the user leaves
/// the app or locks the phone, and iOS retries it when the network comes back.
@MainActor
final class Uploads: NSObject, ObservableObject {
    struct Item: Identifiable, Hashable {
        let id: Int
        var name: String
        var session: String
        var asTake: Bool
        var sent: Int64 = 0
        var total: Int64 = 0
        var done = false
        var failed: String?
        var path: String?
        /// The outbox change this upload belongs to (a take).
        var op: UUID?
        var fraction: Double { total > 0 ? Double(sent) / Double(total) : 0 }
    }

    @Published var items: [Item] = []
    @Published private(set) var chat = ChatUploadState()
    weak var model: Model?
    /// Files still uploading when the user sent the message: each goes to the chat as its own
    /// message once the Mac has it, so the send never waits on an upload (2026-11-02).
    var follow: Set<Int> = []
    var backgroundDone: (() -> Void)?
    private var answers: [Int: Data] = [:]

    nonisolated static let identifier = "de.marvinaziz.takes.phone.uploads"

    lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()

    /// Copies the file into the app's own folder first: the background session needs a file it
    /// can still read after the picker let go of the original.
    @discardableResult
    func send(_ file: URL, name: String, to sessionID: String, asTake: Bool, shot: String? = nil) -> Int? {
        guard let model else { return nil }
        let dir = FileManager.default.temporaryDirectory.appending(path: "outbox")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appending(path: UUID().uuidString + "-" + name)
        do {
            if file.path.hasPrefix(dir.path) { try FileManager.default.moveItem(at: file, to: copy) }
            else { try FileManager.default.copyItem(at: file, to: copy) }
        } catch {
            model.error = "Could not read \(name)."
            return nil
        }
        let task = session.uploadTask(with: model.api.upload(session: sessionID, name: name, asTake: asTake, shot: shot), fromFile: copy)
        task.taskDescription = copy.path
        let size = (try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)?.int64Value ?? 0
        items.append(Item(id: task.taskIdentifier, name: name, session: sessionID, asTake: asTake, total: size))
        task.resume()
        return task.taskIdentifier
    }

    /// A take from the outbox. The file stays where it is: the outbox deletes it once the Mac has it.
    func start(_ op: Outbox.Op, file: URL) {
        guard let model, model.outbox.ownsUpload(op.id) else { return }
        var r = model.outbox.request(op)
        r.timeoutInterval = 600
        let task = session.uploadTask(with: r, fromFile: file)
        task.taskDescription = op.id.uuidString
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        items.removeAll { $0.op == op.id }
        items.append(Item(id: task.taskIdentifier, name: op.name ?? "take", session: op.session,
                          asTake: op.query["as"] == "take", total: size, op: op.id))
        task.resume()
    }

    /// Restored UUID tasks are outbox takes; cancel any that the current pairing does not own.
    func restoreOutbox(_ tasks: [URLSessionTask]) {
        guard let model else { return }
        var active: [UUID] = []
        for task in tasks {
            guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { continue }
            if model.outbox.ownsUpload(id) { active.append(id) }
            else { task.cancel() }
        }
        model.outbox.inFlight(active)
    }

    /// Capture the old IDs so a delayed task-list callback cannot cancel a later pairing's work.
    func cancelOutbox(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
#if DEBUG
        cancelOutboxForTesting?(ids)
#endif
        items.removeAll { $0.op.map(ids.contains) ?? false }
        session.getAllTasks { tasks in
            for task in tasks {
                if let id = task.taskDescription.flatMap(UUID.init(uuidString:)), ids.contains(id) {
                    task.cancel()
                }
            }
        }
    }

#if DEBUG
    var cancelOutboxForTesting: ((Set<UUID>) -> Void)?
#endif

    func clearDone() { items.removeAll { $0.done && $0.failed == nil } }

    func beginChatFile(_ id: Int, in session: String) { chat.begin(id, in: session) }
    func removeChatFile(_ path: String, from session: String) { chat.remove(path, from: session) }

    func sentChatDraft(in session: String) {
        follow.formUnion(chat.sent(in: session))
    }
}

extension Uploads: URLSessionDataDelegate {
    nonisolated func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData _: Int64,
                                totalBytesSent sent: Int64, totalBytesExpectedToSend total: Int64) {
        let id = task.taskIdentifier
        MainActor.assumeIsolated {
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            // The callback comes many times a second: redraw the bar at most once per 1%.
            let t = total > 0 ? total : items[i].total
            let step = max(t / 100, 1)
            guard sent == t || sent / step != items[i].sent / step || items[i].total != t else { return }
            items[i].sent = sent
            items[i].total = t
        }
    }

    nonisolated func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        MainActor.assumeIsolated { answers[id, default: Data()].append(data) }
    }

    nonisolated func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let op = task.taskDescription.flatMap(UUID.init(uuidString:))
        if op == nil, let f = task.taskDescription { try? FileManager.default.removeItem(atPath: f) }
        MainActor.assumeIsolated {
            let body = answers.removeValue(forKey: id) ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            if let op {
                guard model?.outbox.ownsUpload(op) == true else {
                    items.removeAll { $0.id == id }
                    return
                }
                model?.outbox.uploaded(op, status: error == nil ? status : 0,
                                       error: (json?["error"] as? String) ?? error?.localizedDescription)
                // No Mac: the take waits on the phone (the bar says so), no red error.
                if error != nil || status == 0 { items.removeAll { $0.id == id }; return }
            }
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].done = true
            if let error {
                items[i].failed = error.localizedDescription
            } else if status != 200 {
                items[i].failed = (json?["error"] as? String) ?? "The Mac answered \(status)"
            } else {
                items[i].path = json?["path"] as? String
                items[i].sent = items[i].total
                if follow.remove(id) != nil, let p = items[i].path {
                    let session = items[i].session
                    Task { _ = await model?.say("I sent you these from my phone:\n" + p, in: session, from: "Chat") }
                } else if let p = items[i].path {
                    chat.complete(id, path: p)
                }
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundDone?()
            backgroundDone = nil
        }
    }
}
