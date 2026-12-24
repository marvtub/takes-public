import AppKit
import AVFoundation
import SwiftUI

enum Mode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// `screen`: the screen alone, with the mic in its file (the screen pill, 2026-10-13).
    case camera = "Camera", cameraScreen = "Camera + Screen", screen = "Screen"
    var id: String { rawValue }
    var hasCamera: Bool { self != .screen }
    var hasScreen: Bool { self != .camera }
}

enum Phase: Equatable {
    case idle, warming, countdown(Int), starting, recording(Date), finishing
}

// @Observable, not ObservableObject: a view now redraws only for the properties it reads. Before,
// every change (a toast, a notice, the file on the stage) redrew every view that held the model,
// and the menus with them (2026-10-02).
@MainActor
@Observable
final class AppModel {
    let library: Library
    let camera = CameraRecorder()
    private(set) var wifiCamera: WiFiCamera?
    @ObservationIgnored @AppStorage("wifiCameraLastServer") private(set) var lastWiFiServer = ""
    let screen: ScreenRecorder
    /// Claude chats, one per session (Chat.swift).
    let chats = ChatHub()
    /// Posts marked ready, scheduled or posted, with their times.
    let posts = PostQueue()
    /// Long jobs the takes MCP runs (renders and the like), per session (Jobs.swift).
    let jobs = JobBoard()
    /// The start screen's field and what came of its message (Start.swift).
    let start = StartFlow()

    @ObservationIgnored @AppStorage("mode") private var modeStore: Mode = .camera
    @ObservationIgnored @AppStorage("countdown") private var countdownStore = true
    @ObservationIgnored @AppStorage("autoScroll") private var autoScrollStore = true
    @ObservationIgnored @AppStorage("speed") private var speedStore: Double = 40
    @ObservationIgnored @AppStorage("fontSize") private var fontSizeStore: Double = 34
    // The iPhone app keeps the same name for its switch.
    @ObservationIgnored @AppStorage("prompterFollowVoice") private var followVoiceStore = true
    var mode: Mode {
        get { access(keyPath: \.mode); return modeStore }
        set {
            withMutation(keyPath: \.mode) { modeStore = newValue }
            if !newValue.hasCamera, wifiCamera != nil { selectWiFiCamera(nil) }
        }
    }
    var countdownOn: Bool {
        get { access(keyPath: \.countdownOn); return countdownStore }
        set { withMutation(keyPath: \.countdownOn) { countdownStore = newValue } }
    }
    var autoScroll: Bool {
        get { access(keyPath: \.autoScroll); return autoScrollStore }
        set { withMutation(keyPath: \.autoScroll) { autoScrollStore = newValue } }
    }
    var speed: Double {
        get { access(keyPath: \.speed); return speedStore }
        set { withMutation(keyPath: \.speed) { speedStore = newValue } }
    }
    var fontSize: Double {
        get { access(keyPath: \.fontSize); return fontSizeStore }
        set { withMutation(keyPath: \.fontSize) { fontSizeStore = newValue } }
    }
    /// Voice follow (2026-10-07): the prompters keep your place as you talk. Off: they scroll at `speed`.
    var followVoice: Bool {
        get { access(keyPath: \.followVoice); return followVoiceStore }
        set { withMutation(keyPath: \.followVoice) { followVoiceStore = newValue }; syncVoice() }
    }
    let voice = VoiceFollow()
    /// The prompters follow the voice now. False while it can't hear (they scroll at `speed`).
    var following: Bool { followVoice && !voice.failed }

    /// What every prompter shows: a storyboard shot's own lines, else the open script.
    var promptText: String { shot?.say ?? library.current?.activeText ?? "" }
    /// Changes when the prompters show another script (session, variant or shot).
    var promptKey: String {
        guard let doc = library.current else { return "" }
        return shot.map { "\(doc.url.path)#shot-\($0.id)" } ?? "\(doc.url.path)#\(doc.activeDraft)"
    }

    /// The script shows in the notch panel. Record then shows a small stand-in, not a second
    /// prompter that scrolls along with it.
    var notchOpen = false
    /// The screen pill is up. It has record, stop and the notch button, so the notch shows only
    /// the words and keeps its own controls for when you point at it (2026-10-29).
    var screenPillOpen = false
    /// A plugin's clip on the Record stage: its width over its height, so the stage can frame it.
    var stageAspect: CGFloat = 16.0 / 9.0
    var phase: Phase = .idle { didSet { if phase != oldValue { holdCamera() } } }
    var error: String?
    var naming = false
    var scrolling = false {
        // Every teleprompter timer listens for this, including one whose view SwiftUI already replaced.
        didSet {
            if !scrolling { NotificationCenter.default.post(name: .takesStopScrolling, object: nil) }
            if scrolling != oldValue { syncVoice() }
        }
    }
    var resetToken = 0 { didSet { voice.jump(to: 0) } }

    /// Voice follow listens while the script plays.
    private func syncVoice() {
        if scrolling && followVoice { voice.start() } else { voice.stop() }
    }
    /// A take file playing in the left pane instead of the live camera.
    var preview: URL? {
        didSet {
            guard preview != oldValue else { return }
            holdCamera()
            // Only a file with no video drops the player. Closing keeps it: jump(to:) closes and
            // reopens the same file, the view stays, and Space found no player and beeped (2026-11-06).
            if let p = preview, Asset.kind(of: p) != .video { player = nil }
        }
    }
    /// The post tab fills the window and hides the camera, so the camera can stop. It hides the
    /// player too, so a video that plays there stops.
    var postView = false {
        didSet {
            guard postView != oldValue else { return }
            if postView { player?.pause() }
            holdCamera()
        }
    }
    /// Storyboard and B-roll fill the stage too: the camera stops and a playing file pauses, as
    /// under Post. Before, both ran on unseen behind the tab (2026-10-03).
    var stageCovered = false {
        didSet {
            guard stageCovered != oldValue else { return }
            if stageCovered { player?.pause() }
            holdCamera()
        }
    }
    /// A board (performance, comments, styles, the plugins, or a plugin's own: Plugins.swift) fills
    /// the window in place of the sessions. Like the post tab, it hides the camera and the player.
    /// It stays shut while a take records.
    enum Board: Equatable { case performance, comments, styles, plugins, plugin(String) }
    var board: Board? {
        didSet {
            if board != nil && isRecording { board = nil; return }
            guard board != oldValue else { return }
            if board != nil { player?.pause() }
            holdCamera()
            Plugins.emit("board_opened", ["id": Self.boardName(board), "was": Self.boardName(oldValue)])
        }
    }
    /// A board's name in events and in takes:// links: "sessions" for none.
    static func boardName(_ b: Board?) -> String {
        switch b {
        case nil: return "sessions"
        case .performance?: return "performance"
        case .comments?: return "comments"
        case .styles?: return "styles"
        case .plugins?: return "plugins"
        case .plugin(let id)?: return id
        }
    }
    /// The Plugins board with one plugin picked (✦ on a shot before Higgsfield is set up).
    func openPlugin(_ id: String) {
        UserDefaults.standard.set(id, forKey: Plugins.pickedKey)
        board = .plugins
    }
    /// Opens the board, or shuts it when it is already open.
    func toggle(_ b: Board) {
        if !Features.socialBoards, b == .performance || b == .comments { return }
        // Public view: a hidden plugin's board stays shut, e.g. from its menu shortcut (2026-10-22).
        if case .plugin(let id) = b, Plugins.named(id) == nil { return }
        Perf.mark("board \(b)"); board = board == b ? nil : b
    }
    /// The file the Styles board plays on its left, for comments.
    var styleFile: URL?
    let performance = PerfBoard()
    /// The LinkedIn comment drafts and their reviews (Copilot.swift).
    let copilot = CopilotStore()
    /// The player of the file in `preview`, when it is a video. Set by PlayerView.
    @ObservationIgnored weak var player: AVPlayer?
    /// Bumped after a frame is saved, so the Assets tab rescans at once.
    var stillsSaved = 0
    /// Short message over the video ("Saved stills/…"). Clears itself.
    var toast: String?
    /// The toast's icon: a check by default; a job that runs or a failure says so (2026-10-18).
    var toastIcon = "checkmark"
    /// Thumbnails Takes is putting on a video as its cover now (Cover.swift).
    var coverWork: Set<URL> = []
    /// What Claude asked to show while the user looked at something else (open_in_app from a chat
    /// in another session). Takes never jumps there by itself: the session gets a dot, and
    /// going to it shows the file (2026-10-01, parallel sessions). Unseen ones survive a quit or
    /// an update (2026-10-04).
    var notices: [AgentNotice] = AgentNotice.restore(UserDefaults.standard.data(forKey: AgentNotice.key)) {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(notices), forKey: AgentNotice.key) }
    }
    /// A phone that asked to pair (Phone.swift), until the user allows it or not.
    var phonePair: PhonePairRequest?
    /// The server the iPhone app talks to.
    private(set) var phone: PhoneServer?
    /// Drawing an area on the video for a review comment (C).
    var commentMode = false
    /// The review player in the post preview, so C, Space and ←/→ reach it there too.
    @ObservationIgnored weak var postReview: PostReview?
    /// Back and forward (Navigation.swift).
    var trail = NavTrail()
    var navSettle: Task<Void, Never>?
    @ObservationIgnored var navRestoring = false
    /// The cleanup sheet for the open session (Publish.swift).
    var cleaningUp = false
    struct ProjectTrashRequest: Identifiable {
        let id = UUID()
        let project: Project
    }
    var projectTrash: ProjectTrashRequest?

    func askToTrashProject(_ project: Project) {
        guard !captureFenced else { return }
        projectTrash = ProjectTrashRequest(project: project)
    }

    func cancelProjectTrash(_ request: ProjectTrashRequest) {
        if projectTrash?.id == request.id { projectTrash = nil }
    }

    func confirmProjectTrash(_ request: ProjectTrashRequest, move: (URL) throws -> Void = Library.moveToTrash) {
        guard !captureFenced, projectTrash?.id == request.id else { return }
        cancelProjectTrash(request)
        library.trashProject(request.project.url, move: move)
    }

    @ObservationIgnored private var recordTask: Task<Void, Never>?
    @ObservationIgnored var recordStageSize: CGSize?
    private(set) var stageCountdown: StageCountdownStyle?
    private(set) var captureEpoch: UInt64 = 0
    @ObservationIgnored private(set) var captureBoundary = Date()
    @ObservationIgnored private var captureToken: UUID?
    var captureFenced: Bool { captureEpoch % 2 != 0 || phase != .idle }

    /// The native capture operations. Tests can run the same lifecycle without devices or permissions.
    struct CaptureDevices {
        var resumeCamera: @MainActor () async -> Bool
        var startCamera: @MainActor (URL) async throws -> Date
        var startScreen: @MainActor (URL, String?) async throws -> Date
        var cancelStart: @MainActor () -> Void
        var stopCamera: @MainActor () async -> Bool
        var stopScreen: @MainActor () async -> Bool
    }
    @ObservationIgnored private lazy var captureDevices = CaptureDevices(
        resumeCamera: { [camera] in await camera.resume() },
        startCamera: { [camera] in try await camera.startRecording(to: $0) },
        startScreen: { [screen] in try await screen.startRecording(to: $0, micID: $1, target: screen.target) },
        cancelStart: { [camera, screen] in camera.cancelStart(); screen.cancelStart() },
        stopCamera: { [camera] in await camera.stopRecording() },
        stopScreen: { [screen] in await screen.stopRecording() })

    @ObservationIgnored private var pending: Pending?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var changesDuringCapture: Set<String> = []
    @ObservationIgnored private let scout = CommentScout()
    @ObservationIgnored private let watch = FileWatch()

    private struct Pending {
        let doc: SessionDoc
        let folder: URL
        let number: Int
        let cam: URL?
        let camStart: Date?
        let screen: URL?
        let screenStart: Date?
        let script: String?
        let hook: String?
        let shot: String?
    }

    /// The storyboard shot the next take films (the Storyboard tab's Record button). The script
    /// column shows its lines while it records; after the take, the tab goes back to the storyboard.
    var shot: StoryShot?

    /// Opens Record for the shot with the camera on. He starts the take himself when he is ready
    /// (2026-10-10: starting at once left him no time to prepare).
    func record(shot: StoryShot) {
        guard !isRecording else { return }
        self.shot = shot
        preview = nil
        SessionMode.set(.record)
    }

    var isRecording: Bool { phase != .idle }
    /// The Record screen is daylight while you prepare and goes dark from the countdown to the
    /// end of the take: a dark prompter does not light your face, and the change says "on air".
    var lightsDown: Bool { phase != .idle || lightsDownForSnapshot }
    @ObservationIgnored var lightsDownForSnapshot = false

    /// The session on screen, so a switch can save what it showed.
    @ObservationIgnored private var shown: URL?

    @ObservationIgnored var focusHomeScript: URL?
    private(set) var resumedEdit: URL?
    var preparingTake = false { didSet { if preparingTake != oldValue { holdCamera() } } }
    var atHome: Bool { library.selectedSessions.isEmpty && !preparingTake && !captureFenced && preview == nil }

    func chooseMode(_ mode: SessionMode) {
        if library.selectedSessions.isEmpty && board == nil {
            if mode == .record { preparingTake = true }
            else { startFromHome(mode) }
        } else { SessionMode.set(mode) }
    }

    func showHome() {
        guard !captureFenced else { return }
        rememberView()
        shown = nil
        focusHomeScript = nil
        preparingTake = false
        scrolling = false
        shot = nil
        player?.pause()
        player = nil
        pendingSeek = nil
        library.selectedSessions = []
        preview = nil
        board = nil
        chats.onRecord = false
        SessionMode.set(.record)
        holdCamera()
    }

    /// Only an explicit action (or the first words) starts a new document.
    @discardableResult
    func startFromHome(_ mode: SessionMode = .record, text: String? = nil, ask: Bool = false) -> SessionDoc? {
        guard !captureFenced, library.selectedSessions.isEmpty else { return nil }
        if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if library.selectedProject?.lastPathComponent == Demo.project { library.createProject("Inbox") }
        guard let doc = library.createSession() else { return nil }
        SessionMode.set(mode)
        chats.open = ask
        chats.onRecord = ask
        if let text {
            doc.script = text
            focusHomeScript = doc.url
        }
        if ask { chats.chat(doc.url).draft = "Help me write a script about " }
        return doc
    }

    // MARK: The start screen's routes (Start.swift)

    /// What the start screen's field does in the app. Set when the start screen shows.
    func wireStart() {
        // The field's agent and model control is the start chat's own.
        if start.chat == nil { start.chat = chats.boardChat("start") }
        start.actions = StartActions(
            // A route may come in up to 25 s after the message: it acts only while Home still shows.
            ready: { [weak self] in self?.atHome == true && self?.board == nil },
            open: { [weak self] session, tab, message, shown in self?.openFromStart(session, tab: tab, message: message, shown: shown) ?? false },
            new: { [weak self] title, named, message, shown in self?.newFromStart(title, named: named, message: message, shown: shown) ?? false },
            script: { [weak self] text in self?.startFromHome(.write, text: text) != nil },
            answer: { [weak self] message, shown, first in self?.answerOnStart(message, shown: shown, first: first) },
            stop: { [weak self] in self?.chats.existingBoardChat("start")?.stop() })
    }

    /// Work on one video: it opens on the tab where the result will show, and the words are the
    /// next line in its chat. With no words it only opens. False: it did not open.
    @discardableResult
    func openFromStart(_ session: URL, tab: SessionMode?, message: String?, shown: String?) -> Bool {
        guard !captureFenced else { return false }
        // A session renamed or moved since it was tagged: its folder now.
        var session = session
        if !FileManager.default.fileExists(atPath: session.path), let now = Store.followMoves(session) { session = now }
        guard let summary = library.grouped.values.joined().first(where: { $0.url.standardizedFileURL == session.standardizedFileURL }) else {
            show(toast: "That video is not there any more", icon: "exclamationmark.triangle")
            return false
        }
        // A busy chat queues only raw text, losing the distinction between history and the current ask.
        if message != nil, start.continuing, chats.chat(session).running {
            show(toast: "That video’s chat is busy. Try again when it finishes.", icon: "clock")
            return false
        }
        let was = SessionView.read(session)
        // Words with no tab of their own never land on Record: the chat does not show there, and the camera would come on.
        let tab = tab ?? (message != nil && was.mode == .record ? .write : nil)
        if let tab {
            // The session opens on the tab it showed last: make that this tab, and keep its file and time.
            SessionView.write(session, mode: tab, file: was.file, time: was.time)
        }
        library.select(session)
        if let tab { SessionMode.set(tab) }
        guard let message else { return true }
        chats.open = true
        chats.onRecord = tab == .record
        let chat = chats.chat(session)
        // You picked an agent in the start field: the work runs on it. A conversation of this video
        // on another agent goes to Past conversations (a run that goes on keeps its own).
        if start.agentPicked, chat.agent != ChatAgent.current { chat.switchAgent(to: .current) }
        chat.sendFromHome(message, title: summary.title, shown: shown, history: start.history)
        return true
    }

    /// A new video: a new session with a name from the words, on Script, with the words in its chat.
    @discardableResult
    func newFromStart(_ title: String, named: Bool, message: String, shown: String) -> Bool {
        guard let doc = startFromHome(.write) else {
            show(toast: "Takes could not make a new session", icon: "exclamationmark.triangle")
            return false
        }
        rename(doc, to: title, named: named)
        chats.open = true
        chats.chat(doc.url).sendFromHome(message, title: doc.meta.title, shown: shown, history: start.history)
        return true
    }

    /// A question: the start chat answers, and the start screen shows it. Each thread is a new conversation.
    func answerOnStart(_ message: String, shown: String, first: Bool) {
        let chat = chats.boardChat("start")
        if first { chat.reset() }
        start.chat = chat
        let recent = StartRouter.smallTalk(message) || ClaudeChat.isCompact(message) ? "" : StartAnswer.recent(start.videos)
        chat.send(recent + message, title: "Home", onStage: nil, shown: shown)
    }

    func continueEditing(_ draft: SessionView.Draft) {
        guard !captureFenced, library.selectedSessions.isEmpty,
              library.grouped.values.contains(where: { $0.contains { $0.url == draft.session.url && !$0.done } }),
              FileManager.default.fileExists(atPath: draft.session.url.path) else { return }
        library.select(draft.session.url)
        resumedEdit = draft.edit
        chats.onRecord = false
        SessionMode.set(.record)
        if let url = draft.video, FileManager.default.fileExists(atPath: url.path) {
            pendingSeek = draft.time ?? 0
            preview = url
        } else {
            pendingSeek = nil
            preview = nil
        }
    }

    /// Each session opens on the tab and the file it showed last (2026-10-02).
    private func showView(of doc: SessionDoc) {
        rememberView()
        shown = doc.url
        resumedEdit = nil
        preparingTake = false
        focusHomeScript = nil
        pendingSeek = nil
        let v = SessionView.read(doc.url)
        guard !isRecording else { preview = nil; return }
        if let f = opening, Self.inside(f, doc.url) { present(f); return }
        SessionMode.set(v.mode)
        if v.mode == .assets || v.mode == .sounds, let f = v.file, FileManager.default.fileExists(atPath: f.path) {
            // Paused where he left it: a session he clicks past must not start to play.
            pendingSeek = Asset.kind(of: f) == .video ? v.time ?? 0 : nil
            preview = f
        } else {
            preview = nil
        }
    }

    /// Saves the tab and the open file of the session on screen.
    func rememberView() {
        guard let s = shown, !isRecording else { return }
        let tab = SessionMode(rawValue: UserDefaults.standard.string(forKey: "rightTab") ?? "") ?? .record
        let t = preview.flatMap { Asset.kind(of: $0) == .video ? pendingSeek ?? player?.currentTime().seconds : nil }
        SessionView.write(s, mode: tab, file: preview, time: t.flatMap { $0.isFinite ? $0 : nil })
    }

    /// Copies the styles the app ships into the library (StyleLib.seed), off the main thread.
    nonisolated static func seedStyles(_ root: URL) {
        guard !testing else { return }
        let shipped = Bundle.main.bundleURL.appending(path: "Contents/Resources/styles")
        Task.detached(priority: .utility) { StyleLib.seed(from: shipped, root: root) }
    }

    /// Running under swift test (Swift Testing loads no XCTestCase, so that check missed it).
    nonisolated static let testing = NSClassFromString("XCTestCase") != nil
        || ProcessInfo.processInfo.processName.contains("swiftpm-testing-helper")
        || Bundle.main.bundlePath.hasSuffix(".xctest")
        || ProcessInfo.processInfo.arguments.contains { $0.hasSuffix(".xctest") || $0.contains("PackageTests") }

    init(library: Library? = nil, captureDevices: CaptureDevices? = nil, recordingDefaults: UserDefaults? = nil) {
        let library = library ?? Library()
        self.library = library
        screen = ScreenRecorder(defaults: recordingDefaults ?? .standard)
        if let captureDevices { self.captureDevices = captureDevices }
        if let recordingDefaults {
            _modeStore = AppStorage(wrappedValue: .camera, "mode", store: recordingDefaults)
            _lastWiFiServer = AppStorage(wrappedValue: "", "wifiCameraLastServer", store: recordingDefaults)
            _countdownStore = AppStorage(wrappedValue: true, "countdown", store: recordingDefaults)
            _autoScrollStore = AppStorage(wrappedValue: true, "autoScroll", store: recordingDefaults)
        }
        LaunchProbe.step("library")
        // The screen is recorded only from the pill (2026-10-14), and the pill starts closed.
        let captureDefaults = recordingDefaults ?? .standard
        if let mode = captureDefaults.string(forKey: "mode"), mode != Mode.camera.rawValue {
            captureDefaults.set(Mode.camera.rawValue, forKey: "mode")
        }
        // The Styles tab of a session became the Styles board (2026-10-02).
        if UserDefaults.standard.string(forKey: "rightTab") == "library" {
            UserDefaults.standard.set(SessionMode.record.rawValue, forKey: "rightTab")
        }
        // Tests leave the app's logs alone: their perf lines and stall samples went into
        // ~/Library/Logs/Takes beside the app's and read as the app's own (2026-10-04).
        if !Self.testing { Perf.start(); PostFile.warmPortraits(library.root) }
        copilot.askChat = { [chats] text in chats.comments.send(text, title: "Comments", onStage: nil) }
        voice.source = { [weak self] in self?.promptText ?? "" }
        voice.problem = { [weak self] in self?.show(toast: $0) }
        library.onOpen = { [weak self] doc in
            guard let self else { return }
            // Make the session's chat now, not while the chat corner draws (that changed the
            // observed chat list in the middle of a view update).
            _ = self.chats.chat(doc.url)
            self.wire(doc)
            self.showView(of: doc)
            Plugins.emit("session_opened", ["path": doc.url.path, "title": doc.meta.title,
                                            "project": doc.url.deletingLastPathComponent().lastPathComponent])
        }
        // A new session opens with the chat in the half screen beside the recorder: on his first
        // launch Jeremy did not find the chat (2026-10-06).
        library.onCreate = { [weak self] _ in
            guard let self, !self.isRecording else { return }
            self.chats.docked = true
            self.chats.open = true
        }
        if let doc = library.current { _ = chats.chat(doc.url); wire(doc); shown = doc.url }
        screen.refreshDisplays()
        screen.prepareSelection()
        if !Self.testing {
            holdCamera()
            Task { await camera.boot() }
        }
        if !Self.testing {
            Store.markRecording(library.root, false)  // a marker a crash left behind
            phone = PhoneServer(app: self)
            phone?.startIfWanted()
            Transcripts.shared.start(root: { [weak self] in self?.library.root },
                                     paused: { [weak self] in self?.isRecording ?? false })
        }

        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self else { return e }
            return self.handleKey(e)
        }) { monitors.append(m) }
        monitors.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.captureFenced else { return }
                self.library.reload()
                self.screen.refreshDisplays()
            }
        })
        monitors.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.wifiCamera?.close()
                self?.rememberView()
                self?.library.current?.close()
                self?.chats.stopAll()  // a running claude would go on without the app
                ClaudeChat.flushSaves()  // the chats' last saves are on disk before the app ends
            }
        })
        // Changes Claude makes through the MCP server show up without a click: FSEvents tells us,
        // so an idle app does no disk work at all.
        watch.watch(library.root)
        library.onRoot = { [weak self] url in
            self?.watch.watch(url); Self.seedStyles(url); self?.jobs.scan(root: url)
            self?.posts.scanInBackground(url)
            if Features.socialBoards { self?.performance.scan(url) }
        }
        // Jobs: a job's end tells its session's chat (open this run, or with a saved conversation).
        jobs.chatFor = { [chats] s in
            chats.existing(s) ?? (FileManager.default.fileExists(atPath: ClaudeChat.file(s).path) ? chats.chat(s) : nil)
        }
        ClaudeChat.heldNotes = { [jobs] s in jobs.takeHeld(s) }
        if !Self.testing { jobs.scan(root: library.root) }
        monitors.append(NotificationCenter.default.addObserver(forName: .takesJobsChanged, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let s = note.object as? URL { self?.jobs.reload(s) }
            }
        })
        monitors.append(NotificationCenter.default.addObserver(forName: .takesChatIdle, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let s = note.object as? URL { self?.jobs.chatIdle(s) }
            }
        })
        Self.seedStyles(library.root)
        monitors.append(NotificationCenter.default.addObserver(
            forName: .takesFilesChanged, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let paths = note.object as? [String] else { return }
                if self.captureFenced { self.changesDuringCapture.formUnion(paths); return }
                self.refreshLibrary(paths)
            }
        })
        // Scheduled posts still settle in the background. The library needs only a missed-event
        // check every five minutes in front, not a scan of every project every 15 seconds.
        if !Self.testing {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.posts.settle()
                    if !self.captureFenced && NSApp.isActive { self.library.checkForMissedChanges() }
                }
            }
            pollTimer?.tolerance = 5
        }
        // Tests must never touch the real chats: resume() deletes resume.json and the scout
        // archives the live Comments chat and starts a new one (audit #37, 2026-10-11).
        if !Self.testing {
            chats.resume()
            // The build's own lists, not the shown ones: in Public view the admin jobs run on, unseen (2026-10-22).
            if Features.Built.socialBoards {
                scout.waiting = { [copilot] in copilot.review.count }
                scout.start(chats)
            }
            for p in Plugins.built where Plugins.isInstalled(p.id) { p.start?(self) }
        }
        // The camera runs only while you can see it.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didHideNotification,
                     NSApplication.didUnhideNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeMainNotification,
                     NSApplication.didBecomeActiveNotification] {
            monitors.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.holdCamera() }
            })
        }
        LaunchProbe.step("model")
    }

    /// takes://open?path=<project folder, session folder, or a file in a session>
    /// (used by the MCP server's open_in_app tool). Many Claude chats run at once, and the user works
    /// while they do, so a request never changes the screen or plays a video: it waits as a notice
    /// (the pill on the stage, a dot in the sidebar) until he clicks it (2026-10-01).
    func handle(url: URL) {
        // takes://new?text=<words>&title=<page title>: the browser extension. A new Inbox session,
        // shown as a notice like an agent's request.
        if url.scheme == "takes", url.host == "new" {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let value = { (name: String) in q.first { $0.name == name }?.value ?? "" }
            guard let made = library.addSession(script: value("text"), title: value("title")) else { return }
            notices.append(AgentNotice(path: made, session: made))
            return
        }
        guard url.scheme == "takes",
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value else { return }
        let target = URL(fileURLWithPath: path).standardizedFileURL
        // Only this library's files (2026-10-04: a script building a made-up library in /tmp
        // called the MCP tools, and each new session there became a notice here).
        guard Self.inside(target, library.root) else { return }
        // Nothing on screen yet (the app just opened): showing a folder disturbs nothing.
        var isDir: ObjCBool = false
        if library.current == nil, !isRecording, board == nil,
           FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue {
            go(target)
            return
        }
        notices.removeAll { $0.path == target }
        notices.append(AgentNotice(path: target, session: Self.session(containing: target)))
    }

    /// A link or card the user clicked (a file in a chat reply, a post, a Performance row): it opens
    /// now. handle(url:) is for the chats' requests and only leaves a notice; a click went there
    /// too, so a click on a video in the chat only made a notice (2026-10-04).
    func follow(_ url: URL) {
        var path = url.isFileURL ? url.path : nil
        if url.scheme == "takes" {
            path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value
        }
        guard let path else { return }
        let target = URL(fileURLWithPath: path).standardizedFileURL
        guard Self.inside(target, library.root) else { return }
        notices.removeAll { $0.path == target }
        go(target)
    }

    /// The session folder a path is in (or is), if any.
    nonisolated static func session(containing url: URL) -> URL? {
        var dir = url
        while dir.pathComponents.count > 1 {
            if FileManager.default.fileExists(atPath: dir.appending(path: "session.json").path) { return dir.standardizedFileURL }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    /// The notice the stage pill shows: one for the session on screen first, else the newest.
    func notice(for session: URL?) -> AgentNotice? {
        let key = session?.standardizedFileURL
        return notices.last { key != nil && $0.session == key } ?? notices.last
    }

    /// Shows a notice's file now: its session, then the file on the stage.
    nonisolated static func inside(_ url: URL, _ root: URL) -> Bool {
        let r = root.standardizedFileURL.resolvingSymlinksInPath().path
        let u = url.standardizedFileURL.resolvingSymlinksInPath().path
        return u == r || u.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// The user looked at a session's chat: its notices are seen, so they go.
    func seen(_ session: URL) {
        let s = session.standardizedFileURL
        notices.removeAll { $0.session == s }
    }

    func show(_ n: AgentNotice) {
        notices.removeAll { $0.id == n.id }
        go(n.path)
    }

    /// A file a notice or a link asked for, waiting for its session to open.
    @ObservationIgnored private var opening: URL?
    /// Where that file starts playing (a ⌘K search hit).
    @ObservationIgnored private var openingTime: Double?

    /// A file of the session on screen, on the tab that shows it, with the session's chat open
    /// beside it: a script on Script, a storyboard on Storyboard, anything else plays on the
    /// stage with the Assets list.
    private func present(_ f: URL) {
        opening = nil
        defer { openingTime = nil }
        let parts = f.pathComponents
        if parts.contains("storyboard") {
            SessionMode.set(.storyboard)
        } else if f.lastPathComponent == "script.md" || parts.contains("variants") {
            preview = nil
            SessionMode.set(.write)
        } else {
            SessionMode.set(.assets)
            pendingSeek = Asset.kind(of: f) == .video ? openingTime : nil
            preview = f
        }
        chats.open = true
    }

    /// A project, a session, or a file in one: show it.
    func go(_ url: URL) {
        guard !captureFenced else { return }
        var target = url
        var file: URL?
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue,
           StyleLib.owner(containing: target) != nil {
            // A library file: it plays on the Styles board.
            board = .styles
            styleFile = target
            chats.open = true
            return
        } else if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue {
            file = target
            if let p = PostPlatform.shown.first(where: { target.path.hasSuffix("/" + $0.rel) }) {
                // The post opens on its tab, on its platform's side, not on the stage.
                file = nil
                UserDefaults.standard.set("post", forKey: "rightTab")
                UserDefaults.standard.set(p.rawValue, forKey: "postPlatform")
            }
            var dir = target.deletingLastPathComponent()
            while dir.pathComponents.count > 1,
                  !FileManager.default.fileExists(atPath: dir.appending(path: "session.json").path) {
                dir = dir.deletingLastPathComponent()
            }
            target = dir
        }
        // The file shows once its session is on screen. Before (2026-10-04), a 300 ms timer set it,
        // and the session that opened after it put back its last tab: the file played unseen
        // behind Post, Storyboard or B-roll, or the session cleared it.
        opening = file
        defer {
            if let f = opening, let doc = library.current, Self.inside(f, doc.url) { present(f) }
        }
        board = nil
        library.reload()
        // A file in one of your styles: keep the project and session on show.
        if target.standardizedFileURL == library.root.standardizedFileURL { return }
        if library.projects.contains(where: { $0.url.standardizedFileURL == target.standardizedFileURL }) {
            library.selectedProject = target
            return
        }
        let project = target.deletingLastPathComponent()
        library.selectedProject = library.projects.first { $0.url.standardizedFileURL == project.standardizedFileURL }?.url
        if let s = library.sessions.first(where: { $0.url.standardizedFileURL == target.standardizedFileURL }) {
            library.selectedSessions = [s.url]
        }
    }

    private func wire(_ doc: SessionDoc) {
        doc.onScriptSettled = { [weak self, weak doc] in
            guard let self, let doc else { return }
            self.autoName(doc, typing: true)
        }
    }

    // MARK: Camera

    func setWiFiRotation(_ rotation: WiFiRotation?) {
        guard !captureFenced, let wifiCamera else { return }
        wifiCamera.automatic = rotation == nil
        if let rotation { wifiCamera.rotation = rotation }
    }

    /// Leave the native preview mounted but turn its camera and mic off. Never switch sources
    /// under a countdown or fall back to the laptop camera when the network drops.
    func selectWiFiCamera(_ source: WiFiCamera?) {
        guard !captureFenced, source == nil || mode.hasCamera else { return }
        if let previous = wifiCamera {
            source?.rotation = previous.rotation
            source?.automatic = previous.automatic
        }
        wifiCamera?.connected = nil
        wifiCamera?.lost = nil
        wifiCamera?.close()
        wifiCamera = source
        error = nil
        guard let source else { return }
        camera.setPaused(true)
        // The Record window may be hidden while the screen pill owns the connection.
        source.connected = { [weak self] server in self?.lastWiFiServer = server }
        source.canRotate = { [weak self] in
            guard let self, !self.captureFenced else { return false }
            return self.screenPillOpen || (self.preview == nil && self.board == nil && !self.stageCovered)
        }
        source.lost = { [weak self, weak source] in
            guard let self, let source, self.wifiCamera === source else { return }
            self.error = source.problem
            if self.phase.isRolling { self.toggleRecord() }
        }
        do { try source.listen() } catch { self.error = error.localizedDescription; wifiCamera = nil }
    }

    /// The live camera costs the most. Stop it while a file plays over it, the post view covers it,
    /// or no window shows it.
    /// Recording, and the countdown before it, always keep it on.
    func holdCamera() {
        let seen = (NSApp?.windows ?? []).contains { $0.isVisible && $0.canBecomeMain && $0.occlusionState.contains(.visible) }
            || ScreenPill.shared.bubbleShown
        camera.hold(Self.holdsCamera(idle: phase == .idle, preview: (library.current == nil && !preparingTake) || preview != nil || postView || stageCovered || board != nil, seen: seen))
    }

    nonisolated static func holdsCamera(idle: Bool, preview: Bool, seen: Bool) -> Bool {
        idle && (preview || !seen)
    }

    // MARK: Naming

    /// `typing`: called from a pause in typing. Then it waits while a text view has the keys: a
    /// rename moves the folder, and the panes keyed on it rebuild, which drops the cursor and the
    /// undo. The next pause or the next take names it.
    func autoName(_ doc: SessionDoc, typing: Bool = false) {
        let words = doc.script.split { $0.isWhitespace }.count
        guard !doc.meta.named, !naming, phase == .idle, words >= 12, !(typing && Self.editingText) else { return }
        Task { await aiName(doc, typing: typing) }
    }

    func aiName(_ doc: SessionDoc, typing: Bool = false) async {
        guard !naming else { return }
        naming = true
        let title = await Namer.title(for: doc.script, project: doc.projectName)
        naming = false
        guard let title, phase == .idle, library.current === doc, !(typing && Self.editingText) else { return }
        rename(doc, to: title, named: true)
    }

    private static var editingText: Bool { NSApp?.keyWindow?.firstResponder is NSText }

    func rename(_ doc: SessionDoc, to title: String, named: Bool = true) {
        guard !captureFenced else { return }
        library.renameSession(doc, to: title, named: named)
        if library.current === doc { shown = doc.url }
    }

    /// Registers the way back from a rename on the window's undo stack. Undoing it registers
    /// the redo.
    func undoableRename(_ doc: SessionDoc, back old: String) {
        guard let undo = NSApp.keyWindow?.undoManager else { return }
        undo.registerUndo(withTarget: doc) { [weak self] d in
            guard let self, !self.captureFenced else { return }
            let now = d.meta.title
            self.rename(d, to: old)
            self.undoableRename(d, back: now)
        }
        undo.setActionName("Rename")
    }

    // MARK: Recording

    func toggleRecord() {
        switch phase {
        case .idle:
            _ = admitRecord()
        case .warming, .countdown: recordTask?.cancel(); phase = .idle; endShot()
        case .recording:
            guard let token = captureToken, let pending else { return }
            phase = .finishing
            recordTask = Task {
                await stop(pending)
                captureWorkFinished(token)
            }
        case .starting:
            recordTask?.cancel()
            if let wifiCamera { wifiCamera.cancelStart() } else { captureDevices.cancelStart() }
        case .finishing: break
        }
    }

    /// This is also the idle-only entry point for an explicit mod action.
    @discardableResult
    func admitRecord(style: @MainActor () -> StageCountdownStyle? = Plugins.stageCountdown) -> Bool {
        guard !captureFenced else { return false }
        if let wifiCamera, !wifiCamera.ready || !mode.hasCamera {
            error = wifiCamera.problem ?? "Wait for the Wi-Fi camera picture before recording."
            return false
        }
        if mode.hasScreen, !screen.canRecord {
            error = "Pick a screen or window to record."
            return false
        }
        screen.selectionLocked = true
        let token = UUID()
        captureToken = token
        captureBoundary = Date()
        captureEpoch &+= 1
        library.pinCapture()
        stageCountdown = style()
        projectTrash = nil
        // The first press also opens the notch.
        NotchPanel.shared.firstRecord(self)
        recordTask = Task {
            await start()
            captureWorkFinished(token)
        }
        return true
    }

    private func refreshLibrary(_ paths: [String]) {
        library.reload(changed: paths)
        if posts.root != nil { posts.scanInBackground(library.root, changed: paths) }
        if Features.socialBoards, PerfBoard.matters(paths, root: library.root) {
            performance.scan(library.root, grouped: library.grouped)
        }
    }

    private func captureWorkFinished(_ token: UUID) {
        guard captureToken == token else { return }
        recordTask = nil
        guard phase == .idle else { return }
        captureToken = nil
        screen.selectionLocked = false
        library.unpinCapture()
        stageCountdown = nil
        captureBoundary = Date()
        captureEpoch &+= 1
        if !changesDuringCapture.isEmpty {
            let paths = Array(changesDuringCapture)
            changesDuringCapture.removeAll()
            refreshLibrary(paths)
        }
    }

    private func start() async {
        error = nil
        guard !Task.isCancelled, let doc = library.sessionForCapture() else { phase = .idle; return }
        doc.flushScript()
        doc.snapshotDirty()
        preview = nil
        resetToken += 1
        scrolling = false
        // The camera is off on the Storyboard and other covering tabs. It comes on first and the
        // count waits for a live picture, then a beat to get ready (2026-10-10: the iPhone camera
        // was still dark through "3, 2, 1", and a start that timed out threw him back to the board).
        warmedUp = false
        phase = .warming
        let rec = mode
        let woke = rec.hasCamera && wifiCamera == nil ? await captureDevices.resumeCamera() : false
        warmedUp = true
        if Task.isCancelled || phase != .warming { return }
        if woke && countdownOn {
            try? await Task.sleep(for: .seconds(Self.getReady))
            if Task.isCancelled || phase != .warming { return }
        }
        if countdownOn {
            for i in (1...3).reversed() {
                phase = .countdown(i)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || phase != .countdown(i) { return }
            }
        }
        // A native writer that misses its stop callback may still own its path. Each attempt
        // gets a fresh folder, and only finished files can move into the session.
        let folder = doc.url.appending(path: ".capture-\(UUID())", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            self.error = "Could not prepare the recording folder: \(error.localizedDescription)"
            phase = .idle
            return
        }
        phase = .starting
        library.isRecording = true
        Store.markRecording(library.root, true)
        let n = library.reserveTakeNumber(for: doc)
        let nn = String(format: "%02d", n)
        let camURL = rec.hasCamera ? folder.appending(path: "take-\(nn)-camera.mov") : nil
        let screenURL = rec.hasScreen ? folder.appending(path: "take-\(nn)-screen.mov") : nil
        let micID = camera.audioID
        do {
            async let camStart = startCamera(camURL)
            var screenStart: Date?
            if let screenURL { screenStart = try await captureDevices.startScreen(screenURL, micID) }
            let cs = try await camStart
            try Task.checkCancellation()
            guard let started = cs ?? screenStart else { throw RecorderError("Nothing to record.") }
            pending = Pending(doc: doc, folder: folder, number: n, cam: camURL, camStart: cs, screen: screenURL, screenStart: screenStart,
                              script: doc.activeDraft == "main" ? nil : doc.draftName(doc.activeDraft),
                              hook: shot == nil ? HookStore.current(doc.activeText, HookStore.read(doc.url).hooks)?.text : nil,
                              shot: shot?.id)
            phase = .recording(Date())
            for h in Plugins.recordHooks { h.take(TakeMoment(session: doc.url, number: n, started: started)) }
            Plugins.emit("take_started", ["session": doc.url.path, "number": n])
            if autoScroll && Plugins.recordStage(doc.url) == nil { scrolling = true }
            if wifiCamera?.problem != nil { toggleRecord() }
        } catch {
            self.error = wifiCamera?.problem ?? (error is CancellationError ? nil : error.localizedDescription)
            async let a = stopCamera()
            async let b = captureDevices.stopScreen()
            _ = await (a, b)
            try? FileManager.default.removeItem(at: folder)
            library.isRecording = false
            Store.markRecording(library.root, false)
            phase = .idle
            // A failed shot stays on Record with the error and the shot's lines: Record tries again.
        }
    }

    /// Start over (the screen pill): the take so far goes away, files and all, and the count runs again.
    func restartTake() {
        guard case .recording = phase, let p = pending, let token = captureToken else { return }
        phase = .finishing
        recordTask = Task {
            defer { captureWorkFinished(token) }
            scrolling = false
            async let a = stopCamera()
            async let b = captureDevices.stopScreen()
            _ = await (a, b)
            try? FileManager.default.removeItem(at: p.folder)
            pending = nil
            library.isRecording = false
            Store.markRecording(library.root, false)
            for h in Plugins.recordHooks { h.take(TakeMoment(session: p.doc.url, number: p.number, started: nil)) }
            await start()
        }
    }

    /// The camera file of a take, or none for a screen-only take.
    private func startCamera(_ url: URL?) async throws -> Date? {
        guard let url else { return nil }
        try Task.checkCancellation()
        if let wifiCamera { return try await wifiCamera.start(url) }
        return try await captureDevices.startCamera(url)
    }

    private func stopCamera() async -> Bool {
        if let wifiCamera { return await wifiCamera.stop() }
        return await captureDevices.stopCamera()
    }

    /// The camera runs while the phase is .warming: the stage says "Get ready".
    var warmedUp = false

    /// Seconds of live picture before the count, when the camera just came on.
    nonisolated static let getReady: Double = 1.5

    /// Back to the storyboard after a shot's take (or a cancelled one).
    func endShot() {
        guard shot != nil else { return }
        shot = nil
        SessionMode.set(.storyboard)
    }

    private func stop(_ p: Pending) async {
        defer {
            // Keep finished files here if the final move failed (for example, a name collision).
            if (try? FileManager.default.contentsOfDirectory(atPath: p.folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: p.folder)
            }
        }
        scrolling = false
        async let cameraDone = stopCamera()
        async let screenDone = captureDevices.stopScreen()
        let (cameraFinished, screenFinished) = await (cameraDone, screenDone)
        Store.markRecording(library.root, false)
        for h in Plugins.recordHooks { h.take(TakeMoment(session: p.doc.url, number: p.number, started: nil)) }

        let camFile = fileCapture(p.cam, kind: .camera, in: p.doc.url, finished: cameraFinished)
        let screenFile = fileCapture(p.screen, kind: .screen, in: p.doc.url, finished: screenFinished)
        // The two files are separate reads: load both lengths at once.
        async let camLength = Self.duration(camFile)
        async let screenLength = Self.duration(screenFile)
        let (camSecs, screenSecs) = await (camLength, screenLength)
        var takes: [Take] = []
        if let c = camFile, let cs = p.camStart {
            takes.append(Take(number: p.number, kind: .camera, file: c.lastPathComponent,
                              startedAt: cs, duration: camSecs, script: p.script, hook: p.hook, shot: p.shot))
        }
        if let s = screenFile, let ss = p.screenStart {
            takes.append(Take(number: p.number, kind: .screen, file: s.lastPathComponent,
                              startedAt: ss, duration: screenSecs, script: p.script, hook: p.hook, shot: p.shot))
        }
        if !takes.isEmpty {
            p.doc.addTakes(takes, prepare: !Self.testing)
            if p.shot != nil { p.doc.fileShotTake(p.number) }
            Plugins.emit("take_added", Self.takeAdded(p.doc, p.number, source: "mac"))
        }
        pending = nil
        library.isRecording = false
        phase = .idle
        changesDuringCapture.insert(p.doc.url.path)
        if !takes.isEmpty { autoName(p.doc) }
        endShot()
        if !takes.isEmpty, !Self.testing { FirstTake.shared.afterTake(p.doc, number: p.number, library: library) }
    }

    private func fileCapture(_ source: URL?, kind: TakeKind, in session: URL, finished: Bool) -> URL? {
        guard let source else { return nil }
        let device = kind == .camera ? "camera" : "screen"
        guard finished else {
            try? FileManager.default.removeItem(at: source)
            if kind == .screen { try? FileManager.default.removeItem(at: CursorLog.file(for: source)) }
            let message = "The \(device) recording did not finish. Record again."
            error = error.map { "\($0) \(message)" } ?? message
            return nil
        }
        let target = session.appending(path: source.lastPathComponent)
        do {
            try FileManager.default.moveItem(at: source, to: target)
        } catch {
            self.error = "Could not save the \(device) recording: \(error.localizedDescription)"
            return nil
        }
        if kind == .screen {
            let log = CursorLog.file(for: source)
            if FileManager.default.fileExists(atPath: log.path) {
                do { try FileManager.default.moveItem(at: log, to: CursorLog.file(for: target)) }
                catch { self.error = "Could not save the cursor log: \(error.localizedDescription)" }
            }
        }
        return target
    }

    /// The fields of the take_added event: the take's files as they are named now, and its longest length.
    static func takeAdded(_ doc: SessionDoc, _ number: Int, source: String) -> [String: Any] {
        let takes = doc.meta.takes.filter { $0.number == number }
        return ["session": doc.url.path, "number": number, "files": takes.map(\.file),
                "duration": takes.compactMap(\.duration).max() as Any? ?? NSNull(), "source": source]
    }

    private static func duration(_ url: URL?) async -> Double? {
        guard let url, let d = try? await AVURLAsset(url: url).load(.duration), d.isNumeric else { return nil }
        return d.seconds
    }

    // MARK: Stills

    /// A time to seek to when the next video opens (a reply's "v4 @ 0:15" link).
    var pendingSeek: Double?

    /// Opens a file of any session, at a time for a video (a ⌘K search hit).
    func open(_ url: URL, at time: Double?) {
        openingTime = time
        follow(url)
    }

    /// Opens a file in the stage, at a time for a video.
    func jump(to url: URL, at time: Double?, stillAllowed: @escaping @MainActor () -> Bool = { true }) {
        guard FileManager.default.fileExists(atPath: url.path) else { show(toast: "\(url.lastPathComponent) is gone"); return }
        pendingSeek = Asset.kind(of: url) == .video ? time : nil
        if preview == url {
            preview = nil
            DispatchQueue.main.async { if stillAllowed() { self.preview = url } }
        } else { preview = url }
    }

    var canSaveFrame: Bool {
        guard let p = preview, library.current != nil else { return false }
        return Asset.kind(of: p) == .video
    }

    /// A video or still in the player that can take review comments.
    /// A board that takes comments on itself, by plugin id: its comment mode, and C and Esc for it.
    struct BoardComments {
        var mode: () -> Bool
        var toggle: () -> Void
        var end: () -> Void
    }
    static var boardComments: [String: BoardComments] = [:]

    var canComment: Bool {
        guard let p = preview, library.current != nil else { return false }
        return Asset.kind(of: p) == .video || Asset.kind(of: p) == .image
    }

    /// Saves the frame the player shows now into the session's stills/ folder. Pauses first.
    func saveFrame() {
        guard canSaveFrame, let video = preview, let doc = library.current, let player else { return }
        player.pause()
        let time = player.currentTime()
        Task {
            do {
                let url = try await FrameGrabber.save(video: video, at: time, session: doc.url)
                stillsSaved += 1
                show(toast: "Saved stills/\(url.lastPathComponent)")
            } catch {
                show(toast: "Could not save the frame: \(error.localizedDescription)")
            }
        }
    }

    func show(toast text: String, icon: String = "checkmark") {
        toast = text
        toastIcon = icon
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if toast == text { toast = nil }
        }
    }

    // MARK: Keys

    /// Space = play/pause script, ↑/↓ = speed (while recording), Esc cancels the countdown,
    /// S = save the current frame of the video in the player, C = comment on an area of it,
    /// ←/→ = one frame (⇧ one second).
    func handleKey(_ e: NSEvent, in window: NSWindow? = nil) -> NSEvent? {
        // The welcome owns the keys, not the player or recorder underneath it.
        if Onboarding.shared.shown && !captureFenced { return e }
        var c = KeyContext()
        if case .countdown = phase { c.countdown = true }
        switch KeyRouter.captureShortcut(character: e.characters(byApplyingModifiers: []), key: e.keyCode,
                                         modifiers: e.modifierFlags, countdown: c.countdown) {
        case .record?: toggleRecord(); return nil
        case .screenPill?: ScreenPill.shared.toggle(self); return nil
        case nil: break
        }
        let responder = (window ?? e.window ?? NSApp?.keyWindow)?.firstResponder
        if ChatFieldFocus.owns(responder) { return e }
        c.typing = KeyRouter.isTyping(responder)
        if Plugins.key(e, typing: c.typing) { return nil }
        if case .recording = phase { c.recording = true }
        c.hasPreview = preview != nil
        c.videoOnStage = canSaveFrame
        c.canComment = canComment
        c.commentMode = commentMode
        c.hasPlayer = player != nil
        // A board that takes comments on itself (the Site boards, 2026-11-06): C and Esc are its own.
        if case .plugin(let id)? = board, phase == .idle, let hook = Self.boardComments[id] {
            var b = c
            b.canComment = true
            b.commentMode = hook.mode()
            switch KeyRouter.action(key: e.keyCode, modifiers: e.modifierFlags, b) {
            case .toggleComment?: hook.toggle(); return nil
            case .endComment?: hook.end(); return nil
            default: break
            }
        }
        if postView && phase == .idle {
            // The post view hides the stage. Its keys go to the post's review player, if any.
            let review = postReview
            c.hasPreview = true
            c.videoOnStage = review != nil
            c.canComment = review != nil
            c.commentMode = review?.mode ?? false
            c.hasPlayer = review != nil
            guard let review, let action = KeyRouter.action(key: e.keyCode, modifiers: e.modifierFlags, c)
            else { return e }
            switch action {
            case .toggleComment: review.mode.toggle()
            case .endComment: review.mode = false
            case .playPause: review.clock?.toggle()
            case .nudge(let dir, let frame): if let p = review.clock?.player { Self.nudge(p, dir, frame: frame) }
            default: return e
            }
            return nil
        }
        guard let action = KeyRouter.action(key: e.keyCode, modifiers: e.modifierFlags, c) else { return e }
        switch action {
        case .toggleRecord: toggleRecord()
        case .toggleScroll:
            // A plugin on the stage (a reaction clip) takes Space.
            if let hook = Plugins.recordStage(library.current?.url), preview == nil, board == nil,
               isRecording || UserDefaults.standard.string(forKey: "rightTab") == SessionMode.record.rawValue {
                hook.space(self)
            } else {
                scrolling.toggle()
            }
        case .saveFrame: saveFrame()
        case .toggleComment: commentMode.toggle()
        case .endComment: commentMode = false
        case .playPause: if let player { Self.togglePlay(player) }
        case .nudge(let dir, let frame): nudge(dir, frame: frame)
        case .speed(let d): speed = min(300, max(5, speed + Double(d)))
        }
        return nil
    }

    /// Space: like a click on the picture. At the end it starts over; play() there did nothing.
    static func togglePlay(_ player: AVPlayer) {
        guard player.timeControlStatus == .paused else { player.pause(); return }
        if let item = player.currentItem, item.duration.isNumeric,
           player.currentTime().seconds >= item.duration.seconds - 0.05 {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
    }

    /// Moves the video in the player by one second, or by one frame.
    private func nudge(_ dir: Int, frame: Bool) {
        if let player { Self.nudge(player, dir, frame: frame) }
    }

    static func nudge(_ player: AVPlayer, _ dir: Int, frame: Bool) {
        guard let item = player.currentItem else { return }
        player.pause()
        if frame { item.step(byCount: dir); return }
        let d = item.duration.isNumeric ? item.duration.seconds : .greatestFiniteMagnitude
        let t = max(0, min(d, player.currentTime().seconds + Double(dir)))
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// ⌘B: ContentView hides or shows the sidebar.
    func toggleSidebars() {
        NotificationCenter.default.post(name: .takesToggleSidebar, object: nil)
    }

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = library.root
        if panel.runModal() == .OK, let url = panel.url { library.setRoot(url) }
    }
}

extension Notification.Name {
    static let takesStopScrolling = Notification.Name("takesStopScrolling")
}

extension Notification.Name {
    static let takesToggleSidebar = Notification.Name("takesToggleSidebar")
}

/// Something a Claude chat wanted the user to see, held until he looks (AppModel.notices).
struct AgentNotice: Identifiable, Equatable, Codable {
    var id = UUID()
    let path: URL
    /// nil: a project or a library file.
    let session: URL?

    nonisolated static let key = "notices"

    /// The saved notices whose file is still there. A file deleted while Takes was closed
    /// has nothing left to show.
    nonisolated static func restore(_ data: Data?) -> [AgentNotice] {
        guard let data, let saved = try? JSONDecoder().decode([AgentNotice].self, from: data) else { return [] }
        return saved.filter { FileManager.default.fileExists(atPath: $0.path.path) }
    }

    /// The file in words, for the header card: "Edit v2" and "Linux phones" from
    /// edits/linux-phones-v2.mp4. Raw file names read as gibberish (2026-10-04).
    nonisolated static func describe(_ path: URL, session: URL?) -> (what: String, name: String) {
        let path = path.standardizedFileURL
        if let session, path == session.standardizedFileURL { return ("Session", "") }
        let inside = session.map { s in Array(path.pathComponents.dropFirst(s.standardizedFileURL.pathComponents.count)) } ?? []
        let top = inside.count > 1 ? inside[0] : ""
        var stem = path.deletingPathExtension().lastPathComponent
        var version = ""
        if let r = stem.range(of: #"[-_ ]v(\d+)$"#, options: .regularExpression) {
            version = " v" + stem[r].drop { !$0.isNumber }
            stem = String(stem[..<r.lowerBound])
        }
        var isDir: ObjCBool = false
        let folder = path.pathExtension.isEmpty && FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir) && isDir.boolValue
        let what: String
        switch top {
        case "edits": what = "Edit"
        case "thumbnails": what = "Thumbnail"
        case "stills": what = "Frame"
        case "storyboard": what = "Storyboard"
        case "posts": what = "Post"
        case "variants": what = "Script version"
        default:
            if path.lastPathComponent == "script.md" { what = "Script" }
            else if folder { what = session == nil ? "Project" : "Folder" }
            else {
                switch Asset.kind(of: path) {
                case .video: what = "Video"
                case .image: what = "Image"
                case .audio: what = "Audio"
                case .other: what = "File"
                }
            }
        }
        var name = stem.replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        // "script" under "Script", "storyboard" under "Storyboard": say it once.
        if name.lowercased() == what.lowercased() { name = "" }
        if let first = name.first { name = first.uppercased() + name.dropFirst() }
        return (what + version, name)
    }
}
