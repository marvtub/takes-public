import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

@main
enum TakesMain {
    @MainActor static func main() {
        Setup.restoreHome()
        TakesApp.main()
    }
}

struct TakesApp: App {
    /// The Plugins board can turn a plugin off: draw again without it.
    @AppStorage(Plugins.removedKey) private var pluginsRemoved = ""
    /// Public view hides admin menu items: draw the menus again when it flips (2026-10-22).
    @AppStorage(PublicView.key) private var publicViewStored = false
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app = AppModel(library: Library(startAtHome: true))

    init() {
        UserDefaults.standard.removeObject(forKey: "openPublished")
        SessionMode.set(.record)
        Theme.registerFonts(); LaunchProbe.step("fonts")
    }

    var body: some Scene {
        Window("Takes", id: "main") {
            ContentView(library: app.library)
                .environment(app)
                .tint(Theme.accent)
                .font(Theme.body)
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 960, minHeight: 580)
                .overlay(alignment: .top) { PhonePairBanner().environment(app) }
                .overlay { ScreenFindLayer().ignoresSafeArea() }
                .overlay { SearchPalette().menuLayer().environment(app) }
                .overlay { OnboardingLayer().environment(app) }
                .overlay { FirstTakeLayer().environment(app) }
                .overlay { Plugins.autopost.map { $0.layer(app) } }
                .onAppear { NotchPanel.shared.menuBarItem(app) }
                .overlay { UsageAskLayer().environment(app) }
                .sheet(isPresented: Bindable(Releaser.shared).asking) { ReleaseAsk() }
                .task {
                    Onboarding.bigWindowOnce()
                    Onboarding.shared.startIfNew(app.library)
                    FirstTake.shared.settle(app.library)
                    Usage.shared.start(app.library)
                    // ✦ and Assets pick Replicate once its token is in (VideoMaker).
                    if Plugins.isInstalled(ReplicatePage.plugin.id) { await Replicate.shared.refresh() }
                }
                .onOpenURL { app.handle(url: $0) }
        }
        .handlesExternalEvents(matching: ["*"])
        // With no saved frame (the first launch), the window takes the whole screen: out of full
        // screen it stays big, not the 960-wide minimum.
        .defaultWindowPlacement { _, context in WindowPlacement(size: context.defaultDisplay.visibleRect.size) }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutButton()
                if Releaser.available && !PublicView.on {
                    Button(Releaser.shared.menuTitle) { Releaser.shared.confirmAndRun { app.show(toast: $0) } }
                        .disabled(Releaser.shared.running)
                }
                // Public view (2026-10-22): only the user's build has the switch.
                if Plugins.own {
                    Toggle("Public View", isOn: PublicView.binding(app)).keyboardShortcut("p", modifiers: [.command, .option])
                }
            }
            CommandGroup(after: .windowArrangement) {
                if Features.socialBoards {
                    Button("Performance") { app.toggle(.performance) }.keyboardShortcut("j", modifiers: [.command, .shift])
                    Button("Comments") { app.toggle(.comments) }.keyboardShortcut("m", modifiers: [.command, .shift])
                }
                ForEach(Plugins.boards) { p in
                    Button(p.title) { app.toggle(.plugin(p.id)) }.keyboardShortcut(KeyEquivalent(p.key), modifiers: [.command, .shift])
                }
                Button("Styles") { app.toggle(.styles) }.keyboardShortcut("y", modifiers: [.command, .shift])
                Button("Plugins") { app.toggle(.plugins) }.keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Chat with Takes") { app.toggleChat() }.keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(before: .sidebar) {
                Button("Toggle Sidebar") { app.toggleSidebars() }.keyboardShortcut("b")
                Divider()
                ForEach(SessionMode.allCases) { m in
                    Button(m.title) { app.chooseMode(m) }
                        .keyboardShortcut(KeyEquivalent(m.shortcut), modifiers: .command)
                        .disabled(app.isRecording)
                }
                Divider()
                Button("Bigger Text") { TextSize.shared.bigger(); app.show(toast: "Text: \(TextSize.shared.name)") }
                    .keyboardShortcut("=")
                Button("Smaller Text") { TextSize.shared.smaller(); app.show(toast: "Text: \(TextSize.shared.name)") }
                    .keyboardShortcut("-")
                Button("Normal Text") { TextSize.shared.step = 0; app.show(toast: "Text: Normal") }
                    .keyboardShortcut("0")
                Divider()
            }
            // "Takes Help" said help isn't available (2026-10-22). Ask Takes and Send Feedback have
            // no shortcut here: ⇧⌘L and ⇧⌘E already belong to the Window menu.
            CommandGroup(replacing: .help) {
                HelpButton(title: "Takes Help", page: .guide).keyboardShortcut("?", modifiers: .command)
                HelpButton(title: "Keyboard Shortcuts", page: .shortcuts).keyboardShortcut("/", modifiers: .command)
                Link("What’s New in Takes", destination: HelpCenter.releases)
                Divider()
                Button("Show Welcome Again") { Onboarding.shared.show() }
                    .disabled(app.captureFenced || Onboarding.shared.shown || FirstTake.shared.shown)
                Button("Add the Demo Session") { Task { await Demo.shared.add(app.library) } }
                    .disabled(Demo.shared.working || app.isRecording || Onboarding.shared.shown)
                Button("Show First Take Again") { if let doc = app.library.current { FirstTake.shared.show(doc) } }
                    .disabled(app.library.current?.meta.takes.isEmpty ?? true || app.isRecording)
                Divider()
                Button("Ask Takes…") { app.openChat() }
                Link("Send Feedback…", destination: HelpCenter.newIssue)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Session") { app.showHome() }.keyboardShortcut("n")
                    .disabled(Onboarding.shared.shown || app.captureFenced)
                Button("Search…") { MediaSearch.shared.shown.toggle() }.keyboardShortcut("k")
                    .disabled(Onboarding.shared.shown || app.isRecording)
            }
            CommandMenu("Record") {
                Button("Start / Stop Recording") { app.toggleRecord() }.keyboardShortcut("r")
                    .disabled(Onboarding.shared.shown)
                Button("Play / Pause Script") { app.scrolling.toggle() }.keyboardShortcut("p")
                Button("Script to Top") { app.resetToken += 1 }.keyboardShortcut(.upArrow, modifiers: .command)
                Toggle("Follow My Voice", isOn: Binding(get: { app.followVoice }, set: { app.followVoice = $0 }))
                Divider()
                Button("Script in the Notch") { NotchPanel.shared.toggle(app) }.keyboardShortcut("n", modifiers: [.command, .option])
                Button("Screen Pill") { ScreenPill.shared.toggle(app) }.keyboardShortcut("r", modifiers: [.command, .option])
                PrompterWindowButton()
                Divider()
                Button("Bigger Script") { app.fontSize = min(96, app.fontSize + 4) }.keyboardShortcut("=", modifiers: [.command, .option])
                Button("Smaller Script") { app.fontSize = max(14, app.fontSize - 4) }.keyboardShortcut("-", modifiers: [.command, .option])
                Divider()
                Button("Reveal Library in Finder") { app.library.reveal(app.library.root) }
                Button("Change Library Folder…") { app.chooseLibraryFolder() }
                Divider()
                PhoneMenuItem()
            }
        }
        Window("Prompter", id: "prompter") {
            PrompterWindowView().environment(app).tint(Theme.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 960, height: 600)
        Window("Takes Help", id: "help") {
            HelpView().environment(app).tint(Theme.accent).foregroundStyle(Theme.ink)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        Window("About Takes", id: "about") {
            AboutView().environment(app).tint(Theme.accent).foregroundStyle(Theme.ink)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        // ⌘,: archived sessions live here, out of the sidebar (2026-10-03).
        Settings {
            SettingsView(library: app.library)
                .environment(app)
                .tint(Theme.accent)
                .font(Theme.body)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Not while the screen pill has put the window away (2026-10-14: Takes quit on Screen).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !ScreenPill.shared.holdsWindows }
    }

    /// A Dock click while the pill is up closes the pill and brings Takes back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            guard ScreenPill.shared.holdsWindows else { return true }
            ScreenPill.shared.hide()
            return false
        }
    }

    /// Launch and each return to Takes: the chat header names the exact Claude model (hourly at most).
    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated { ClaudeModels.refresh() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.start()
        AgentSetup.run()
        Setup.shared.start()
        Look.shared.applyMode()
        _ = NSWindow.keepFullScreenOnEscape
        ScreenFind.shared.install()
        MediaSearch.shared.start()
        MainActor.assumeIsolated { LaunchProbe.step("launched") }
        // Snapshot tests render their own views. Never expose the running window or a file writer
        // to unauthenticated cross-process requests (2026-10-31).
    }
}

extension NSWindow {
    /// Esc that no view takes ends at the window, and a full-screen window leaves full screen on it.
    /// Takes uses Esc to close drafts, fields and comment mode, so one press too many dropped the user
    /// out of full screen (2026-10-05). ⌃⌘F and the green button still leave it.
    static let keepFullScreenOnEscape: Void = {
        let sel = #selector(NSResponder.cancelOperation(_:)), ours = #selector(NSWindow.takesCancelOperation(_:))
        guard let original = class_getInstanceMethod(NSWindow.self, sel),
              let replacement = class_getInstanceMethod(NSWindow.self, ours) else { return }
        // NSWindow may only inherit cancelOperation: add ours to NSWindow so NSResponder stays untouched.
        if class_addMethod(NSWindow.self, sel, method_getImplementation(replacement), method_getTypeEncoding(replacement)) {
            class_replaceMethod(NSWindow.self, ours, method_getImplementation(original), method_getTypeEncoding(original))
        } else {
            method_exchangeImplementations(original, replacement)
        }
    }()

    @objc func takesCancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { return }
        takesCancelOperation(sender)  // swapped: this runs the original
    }
}

struct ContentView: View {
    /// The Plugins board can turn a plugin off: draw again without it.
    @AppStorage(Plugins.removedKey) private var pluginsRemoved = ""
    @Environment(AppModel.self) var app
    var library: Library
    @AppStorage("sidebar") private var savedColumns = "all"
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = 240
    /// The session tab, only so back and forward see it change.
    @AppStorage("rightTab") private var tab = SessionMode.record.rawValue
    @State private var fullScreen = false
    /// How far the sidebar is open, 0 to 1. Only this number animates on ⌘B (2026-10-11).
    @State private var drawer: CGFloat = 1
    /// The sidebar stays in the tree until it has slid shut.
    @State private var sidebarMounted = true

    // Sidebar | the session or a board. Our own columns, not NavigationSplitView: its sidebar
    // floats as an inset card on macOS 26, and this one runs the full height of the window.
    private var showsSidebar: Bool { savedColumns != "detailOnly" }

    /// Sidebar hidden: the page title starts after ‹ › instead of under them.
    private var titleInset: CGFloat {
        showsSidebar ? 0 : max(0, Chrome.navEnd(fullScreen: fullScreen) - Chrome.rail - 8)
    }

    private var boardTitle: String {
        switch app.board {
        case .performance?: return "Performance"
        case .styles?: return "Styles"
        case .comments?: return "Comments"
        case .plugins?: return "Plugins"
        case .plugin(let id)?: return Plugins.named(id)?.title ?? ""
        default: return ""
        }
    }

    var body: some View {
        let _ = Perf.body("ContentView")
        @Bindable var bindings = app
        // ⌘B: the content takes its new width at once and only the sidebar slides. Animating the
        // width made every board lay out again on each frame, which looked jumpy.
        // Since 2026-10-11 the page slides with the sidebar's edge (an offset, no new layout), and
        // the sidebar is clipped to its column, so its text never runs over the board rail.
        // The frame as in Codex (Rail.swift): the top row, the board rail, the session list, the page.
        ZStack(alignment: .topLeading) {
            content
                .environment(\.titleInset, titleInset)
                .padding(.leading, Chrome.rail + (showsSidebar ? sidebarWidth : 0))
                // Never wider than the window: content that wanted more width made the whole
                // stack wider and centred it, so the left edge went under the sidebar and was cut
                // off (2026-10-03). Now anything too wide runs out on the right.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .animation(nil, value: savedColumns)
                .modifier(DrawerOffset(open: drawer, target: showsSidebar ? 1 : 0, width: sidebarWidth))
            // A mod may draw the rail and the sidebar (2026-11-07, admin Mods); Takes's own until one has drawn.
            Group { if let rail = Plugins.slot("rail") { rail } else { BoardRail() } }
                .padding(.top, Chrome.bar)
                .frame(maxHeight: .infinity, alignment: .top)
            if sidebarMounted {
                Group { if let side = Plugins.slot("sidebar") { side } else { Sidebar(library: library) } }
                    .sheet(item: $bindings.projectTrash) { request in
                        let p = request.project
                        let n = library.grouped[p.url]?.count ?? 0
                        TakesConfirm(title: "Move \u{201C}\(p.name)\u{201D} to the Trash?",
                                     message: n == 0 ? "The project is empty." : "Its \(n == 1 ? "session goes" : "\(n) sessions go") with it. You can put it back from the Trash in Finder.",
                                     confirm: "Move to Trash", danger: true,
                                     onConfirm: { app.confirmProjectTrash(request) },
                                     onCancel: { app.cancelProjectTrash(request) })
                    }
                    .padding(.top, Chrome.bar)
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity)
                    // A drawer: it comes out from under the rail and is cut at the column's edge.
                    .opacity(0.4 + 0.6 * drawer)
                    .frame(width: sidebarWidth * drawer, alignment: .trailing)
                    .clipped()
                    .liveLayer(showsSidebar)
                    // Drag the list's right edge to make it wider or narrower.
                    .overlay(alignment: .trailing) {
                        Color.clear.frame(width: 8).contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("shell"))
                                .onChanged { v in sidebarWidth = min(max(v.location.x - Chrome.rail, 200), 340) })
                    }
                    .padding(.leading, Chrome.rail)
            }
            // ‹ › and the sidebar button in the top row, beside the traffic lights (Navigation.swift).
            NavButtons()
                .padding(.leading, Chrome.navX(fullScreen: fullScreen))
                .frame(height: Chrome.bar)
        }
        .coordinateSpace(name: "shell")
        .background(Theme.surface)
        .background(TrafficLights())
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in fullScreen = false }
        .onReceive(NotificationCenter.default.publisher(for: .takesToggleSidebar)) { _ in
            let opening = !showsSidebar
            if opening { sidebarMounted = true }
            withAnimation(Theme.drawer) {
                savedColumns = opening ? "all" : "detailOnly"
                drawer = opening ? 1 : 0
            } completion: {
                if !showsSidebar { sidebarMounted = false }
            }
        }
        .onChange(of: library.selectedSessions) { _, sel in
            app.board = nil  // ⌘N, a link
        }
        .onChange(of: app.board) { app.noteSpot() }
        .onChange(of: library.current?.url) {
            // Wait for selection and preview to settle together. Continue must not start the camera.
            app.holdCamera()
            app.noteSpot()
        }
        .onChange(of: tab) { app.noteSpot() }
        .onAppear {
            LaunchProbe.step("window")
            app.trail.visit(app.spotNow)
            drawer = showsSidebar ? 1 : 0
            sidebarMounted = showsSidebar
            fullScreen = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.fullScreen) }
        }
    }

    /// The session or a board.
    private var content: some View {
        ZStack {
            // Under a board and the session as they cross-fade: no see-through frame.
            Theme.surface
            if app.board == nil {
                DetailView(library: library, camera: app.camera, screen: app.screen)
                    .transition(.page)
            } else {
                // A board: its name in the top row, the board in the panel under it.
                VStack(spacing: 0) {
                    BoardTitleBar(title: boardTitle)
                    boards.pagePanel()
                }
                .transition(.page)
            }
        }
        .animation(.page, value: app.board == nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The open board.
    private var boards: some View {
        ZStack {
            Theme.canvas
            if app.board == .performance {
                ChatSlot(hub: app.chats, target: ChatTarget(chat: app.chats.board, title: "Performance", session: nil)) {
                    PerformanceView(board: app.performance, root: library.root) { app.follow($0) }
                }
                .overlay(alignment: .bottomTrailing) {
                    BoardChatCorner(hub: app.chats).padding(18)
                }
                .transition(.page)
            } else if app.board == .styles {
                ChatSlot(hub: app.chats, target: ChatTarget(chat: app.chats.styles, title: "Styles", session: nil)) {
                    StylesBoard(root: library.root)
                }
                .overlay(alignment: .bottomTrailing) {
                    BoardChatCorner(hub: app.chats, styles: true).padding(18)
                }
                .transition(.page)
            } else if app.board == .comments {
                CommentsBoard(hub: app.chats, store: app.copilot, root: library.root)
                    .transition(.page)
            } else if app.board == .plugins {
                PluginsBoard().transition(.page)
            } else if case .plugin(let id)? = app.board, let board = Plugins.named(id)?.board {
                board(app).transition(.page)
            }
        }
        .animation(.page, value: app.board)
    }
}

/// Two panes with a draggable divider whose position is remembered between launches.
struct PersistentSplit<Left: View, Right: View>: View {
    @AppStorage("splitRatio") private var ratio: Double = 0.5
    let minLeft: CGFloat
    let minRight: CGFloat
    let left: Left
    let right: Right

    init(minLeft: CGFloat, minRight: CGFloat, @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.minLeft = minLeft
        self.minRight = minRight
        self.left = left()
        self.right = right()
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let lw = min(max(w * ratio, minLeft), max(minLeft, w - minRight))
            HStack(spacing: 0) {
                left.frame(width: lw)
                Rectangle().fill(Theme.border).frame(width: 1)
                    .overlay {
                        Color.clear.frame(width: 10).contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("split"))
                                .onChanged { v in ratio = min(max(v.location.x / w, 0.15), 0.85) })
                    }
                right.frame(maxWidth: .infinity)
            }
        }
        .coordinateSpace(name: "split")
    }
}

// MARK: - Sidebar

/// Setup, Update and Release at the foot of the session list. The boards moved to the rail
/// (Rail.swift, 2026-10-11).
struct BoardRows: View {
    @Environment(AppModel.self) var app

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SetupButton()
            UpdateButton(library: app.library)
            if PublicView.on { PublicViewPill() } else { ReleaseRow() }
        }
    }
}

// MARK: - Drag to reorder

extension View {
    /// Drag this row onto another to take its slot. The list moves live while you drag.
    func reorderable<ID: Hashable>(_ id: ID, dragging: Binding<ID?>,
                                   move: @escaping (ID, ID) -> Void) -> some View {
        self
            .onDrag {
                dragging.wrappedValue = id
                return NSItemProvider(object: String(describing: id) as NSString)
            }
            .onDrop(of: [.text], delegate: ReorderDrop(target: id, dragging: dragging, move: move))
    }
}

/// A project header: a dragged project takes its slot, a dragged session moves into it.
struct ProjectDrop: DropDelegate {
    let project: URL
    @Binding var draggingProject: URL?
    @Binding var draggingSession: URL?
    @Binding var over: URL?
    let reorder: (URL, URL) -> Void
    let moveIn: (URL) -> Void

    func dropEntered(info: DropInfo) {
        if let d = draggingProject, d != project { withAnimation(Theme.motion) { reorder(d, project) } }
        if draggingSession != nil { over = project }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { if over == project { over = nil } }
    func performDrop(info: DropInfo) -> Bool {
        if let s = draggingSession { moveIn(s) }
        draggingProject = nil; draggingSession = nil; over = nil
        return true
    }
    func validateDrop(info: DropInfo) -> Bool { draggingProject != nil || draggingSession != nil }
}

/// A session row: a session of the same project takes its slot; one from another project moves in.
struct SessionDrop: DropDelegate {
    let target: URL
    @Binding var dragging: URL?
    @Binding var over: URL?
    let reorder: (URL, URL) -> Void
    let moveIn: (URL) -> Void

    private var project: URL { target.deletingLastPathComponent().standardizedFileURL }
    private func foreign(_ d: URL) -> Bool { d.deletingLastPathComponent().standardizedFileURL != project }

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        if foreign(d) { over = project } else { withAnimation(Theme.motion) { reorder(d, target) } }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) {}
    func performDrop(info: DropInfo) -> Bool {
        if let d = dragging, foreign(d) { moveIn(d) }
        dragging = nil; over = nil
        return true
    }
    func validateDrop(info: DropInfo) -> Bool { dragging != nil }
}

struct ReorderDrop<ID: Hashable>: DropDelegate {
    let target: ID
    @Binding var dragging: ID?
    let move: (ID, ID) -> Void

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        withAnimation(Theme.motion) { move(d, target) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) {}
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
    func validateDrop(info: DropInfo) -> Bool { dragging != nil }
}

/// A sidebar row: a soft well on hover, a paper card when selected.
struct SideRow<Content: View>: View {
    let selected: Bool
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        content
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9).fill(Theme.paper)
                        .shadow(color: Theme.shadow, radius: 6, y: 2)
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border, lineWidth: 0.5))
                } else if hover {
                    RoundedRectangle(cornerRadius: 9).fill(Theme.hover)
                }
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(Theme.motion, value: hover)
            .animation(Theme.motion, value: selected)
    }
}

struct SessionList: View {
    @Environment(AppModel.self) var app
    var library: Library
    @ObservedObject var queue: PostQueue
    var filter = ""
    @State private var anchor: URL?
    @State private var dragging: URL?
    @State private var draggingProject: URL?
    /// The project a dragged session would move into, lit while it hovers.
    @State private var dropProject: URL?
    @State private var renaming: URL?
    @State private var newName = ""
    /// Renames typed while a chat works in the project: the folder moves once it is done.
    @State private var pendingNames: [URL: String] = [:]
    @FocusState private var focused: Bool
    @FocusState private var naming: Bool
    /// Folded projects, and projects with their published sessions open, by folder name.
    @AppStorage("foldedProjects") private var folded = ""
    @AppStorage("openPublished") private var openPublished = ""
    @State private var showNewProject = false
    @State private var newProject = ""

    var body: some View {
        let _ = Perf.body("SessionList")
        let ready = Set(queue.posts.filter { $0.content.status != .draft }.map(\.session.standardizedFileURL))
        let booked = Dictionary(grouping: queue.posts.filter { $0.content.status == .scheduled },
                                by: \.session.standardizedFileURL)
        let rows = visible
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(library.projects) { p in
                        let shown = matching(p.url)
                        if (filter.isEmpty && !Self.hidden(p, library.grouped[p.url] ?? [])) || !shown.isEmpty {
                            section(p, shown, ready: ready, booked: booked)
                        }
                    }
                    if filter.isEmpty && !library.projects.isEmpty {
                        Button { newProject = ""; showNewProject = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).frame(width: 8)
                                Text("New project")
                            }
                            .font(Theme.sans(12, .medium)).foregroundStyle(Theme.faint)
                            .padding(.horizontal, 10).frame(height: 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 14)
                        .disabled(library.isRecording)
                    }
                    if !filter.isEmpty && rows.isEmpty {
                        Text("No session matches \u{201C}\(filter)\u{201D}.").font(Theme.sans(12)).foregroundStyle(Theme.faint)
                            .padding(.horizontal, 10).padding(.top, 14)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
                .animation(Theme.motion, value: rows)
            }
            .onChange(of: anchor) { _, a in if let a { withAnimation(Theme.motion) { proxy.scrollTo(a) } } }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { renaming == nil ? move(-1) : .ignored }
        .onKeyPress(.downArrow) { renaming == nil ? move(1) : .ignored }
        .onKeyPress(characters: ["a"], phases: .down) { press in
            guard press.modifiers.contains(.command), renaming == nil else { return .ignored }
            library.selectedSessions = Set(library.sessions.map(\.url))
            return .handled
        }
        .disabled(app.isRecording)
        .sheet(isPresented: $showNewProject) {
            TakesConfirm(title: "New project", confirm: "Create", field: $newProject, fieldPrompt: "Name",
                         onConfirm: { showNewProject = false; library.createProject(newProject) },
                         onCancel: { showNewProject = false })
        }
        .overlay {
            if library.projects.isEmpty {
                ContentUnavailableView("No sessions", systemImage: "video",
                                       description: Text("\u{2318}N for a new session, or just hit \u{2318}R."))
            }
        }
    }

    // MARK: Sections (2026-10-02): each project is a section, folded or open.

    private func names(_ raw: String) -> Set<String> { Set(raw.split(separator: "\n").map(String.init)) }
    private func isFolded(_ p: URL) -> Bool { filter.isEmpty && names(folded).contains(p.lastPathComponent) }
    private func publishedOpen(_ p: URL) -> Bool { !filter.isEmpty || names(openPublished).contains(p.lastPathComponent) }
    private func toggle(_ raw: inout String, _ name: String) {
        var set = names(raw)
        if set.contains(name) { set.remove(name) } else { set.insert(name) }
        raw = set.sorted().joined(separator: "\n")
    }

    /// A project with nothing left to show: all its sessions are archived, or it is an empty
    /// Inbox (2026-10-03). A new, empty project still shows, so you can fill it.
    static func hidden(_ p: Project, _ all: [SessionSummary]) -> Bool {
        let live = all.filter { !$0.archived }
        return live.isEmpty && (!all.isEmpty || p.name == "Inbox")
    }

    /// Archived sessions stay out of the sidebar; Settings lists them (2026-10-03).
    private func matching(_ p: URL) -> [SessionSummary] {
        let all = (library.grouped[p] ?? []).filter { !$0.archived }
        return filter.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(filter) }
    }

    /// The sessions on screen, top to bottom: the arrow keys walk them.
    private var visible: [URL] {
        library.projects.flatMap { p -> [URL] in
            guard !isFolded(p.url) else { return [] }
            let open = publishedOpen(p.url)
            return matching(p.url).filter { !$0.done || open }.map(\.url)
        }
    }

    @ViewBuilder
    private func section(_ p: Project, _ shown: [SessionSummary],
                         ready: Set<URL>, booked: [URL: [QueuedPost]]) -> some View {
        let fold = isFolded(p.url)
        header(p, count: shown.count, folded: fold)
        if !fold {
            let live = shown.filter { !$0.done && booked[$0.url.standardizedFileURL] == nil }
            // Scheduled: the next post to go out first.
            let scheduled = shown.filter { !$0.done && booked[$0.url.standardizedFileURL] != nil }
                .sorted { Self.next(booked[$0.url.standardizedFileURL]) < Self.next(booked[$1.url.standardizedFileURL]) }
            let published = shown.filter(\.done)
            ForEach(live) { row($0, ready: ready.contains($0.url.standardizedFileURL)) }
            ForEach(scheduled) { row($0, ready: true, booked: booked[$0.url.standardizedFileURL] ?? []) }
            if !published.isEmpty {
                let open = publishedOpen(p.url)
                Button { withAnimation(Theme.motion) { toggle(&openPublished, p.name) } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 8)
                        Text("Published")
                        Text("\(published.count)").monospacedDigit().foregroundStyle(Theme.faint.opacity(0.7))
                        Spacer()
                    }
                    .font(Theme.sans(12, .medium)).foregroundStyle(Theme.faint)
                    .padding(.horizontal, 10).frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open { ForEach(published) { row($0, ready: false) } }
            }
            if shown.isEmpty {
                Button { library.createSession(in: p.url) } label: {
                    Text("No sessions yet").font(Theme.sans(12)).foregroundStyle(Theme.faint)
                        .padding(.leading, 26).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .help("Click for a new session")
            }
        }
    }

    /// A project: click folds it, + adds a session, double-click renames it, drag moves it.
    private func header(_ p: Project, count: Int, folded fold: Bool) -> some View {
        let dir = p.url.standardizedFileURL
        let waiting = app.notices.contains { $0.session?.deletingLastPathComponent().standardizedFileURL == dir }
        // Renaming moves the folder under a working chat: wait until it is done.
        let busy = app.chats.all.contains { c in
            c.running && c.session?.deletingLastPathComponent().standardizedFileURL == dir
        }
        let blocked = busy || app.isRecording
        return ProjectHeader(name: pendingNames[p.url] ?? p.name, count: count, folded: fold, waiting: waiting,
                             dropping: dropProject == p.url,
                             renaming: renaming == p.url, newName: $newName, naming: $naming,
                             toggle: { withAnimation(Theme.motion) { toggle(&folded, p.name) } },
                             add: { library.createSession(in: p.url) },
                             commit: { finishRename(p) },
                             cancel: { renaming = nil })
            .padding(.top, p.url == library.projects.first?.url ? 4 : 18).padding(.bottom, 2)
            .onDrag {
                draggingProject = p.url
                return NSItemProvider(object: p.url.path as NSString)
            }
            // A project dropped here takes its slot; a session dropped here moves into it.
            .onDrop(of: [.text], delegate: ProjectDrop(project: p.url, draggingProject: $draggingProject,
                                                       draggingSession: $dragging, over: $dropProject,
                                                       reorder: { library.moveProject($0, to: $1) },
                                                       moveIn: { moveIn($0, to: p.url) }))
            .takesContextMenu { [library, recording = app.captureFenced] in
                MenuButton("New session", icon: "plus") { library.createSession(in: p.url) }
                // While a chat works here, the new name shows at once and the folder moves after.
                MenuButton("Rename\u{2026}", icon: "pencil") { startRename(p) }
                MenuButton("Reveal in Finder", icon: "folder") { library.reveal(p.url) }
                MenuDivider()
                MenuButton("Move project to Trash\u{2026}", icon: "trash", enabled: !(busy || recording), danger: true) {
                    app.askToTrashProject(p)
                }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { startRename(p) })
            .onChange(of: blocked) { _, b in
                if !b, let name = pendingNames.removeValue(forKey: p.url) { applyRename(p, to: name) }
            }
    }

    /// A session dragged into another project. A selected session takes the rest of the
    /// selection with it. Not while it records or a chat works in it: the folder moves.
    private func moveIn(_ session: URL, to project: URL) {
        let urls = library.selectedSessions.contains(session) ? library.selectedSessions : [session]
        let moving = urls.filter { $0.deletingLastPathComponent().standardizedFileURL != project.standardizedFileURL }
        guard !moving.isEmpty else { return }
        let busy = moving.contains { u in app.chats.all.contains { $0.running && $0.session?.standardizedFileURL == u.standardizedFileURL } }
        if app.captureFenced || busy {
            app.show(toast: app.captureFenced ? "Stop the take first, then move the session" : "Takes is working in it. Move it when it is done.")
            return
        }
        let name = library.projects.first { $0.url.standardizedFileURL == project.standardizedFileURL }?.name ?? project.lastPathComponent
        withAnimation(Theme.motion) {
            library.moveSessions(Set(moving), to: project)
            if isFolded(project) { toggle(&folded, name) }
        }
        app.show(toast: moving.count == 1 ? "Moved to \(name)" : "Moved \(moving.count) sessions to \(name)")
    }

    private func startRename(_ p: Project) {
        newName = pendingNames[p.url] ?? p.name
        renaming = p.url
        DispatchQueue.main.async { naming = true }
    }

    private func finishRename(_ p: Project) {
        guard renaming == p.url else { return }
        renaming = nil
        let dir = p.url.standardizedFileURL
        let busy = app.chats.all.contains { c in
            c.running && c.session?.deletingLastPathComponent().standardizedFileURL == dir
        }
        if busy || app.isRecording {
            pendingNames[p.url] = newName
            app.show(toast: busy ? "Renames when the chat in this project is done" : "Renames when the take is done")
            return
        }
        pendingNames[p.url] = nil
        applyRename(p, to: newName)
    }

    private func applyRename(_ p: Project, to name: String) {
        guard let moved = library.renameProject(p.url, to: name), moved != p.url else { return }
        // The fold and published states follow the new name.
        var f = names(folded)
        if f.remove(p.name) != nil { f.insert(moved.lastPathComponent); folded = f.sorted().joined(separator: "\n") }
        var o = names(openPublished)
        if o.remove(p.name) != nil { o.insert(moved.lastPathComponent); openPublished = o.sorted().joined(separator: "\n") }
    }

    /// When the first of these posts goes out; no time sorts last.
    private static func next(_ posts: [QueuedPost]?) -> Date {
        posts?.compactMap(\.content.at).min() ?? .distantFuture
    }

    /// One line per session (2026-10-03): a status dot only when there is something to say, the
    /// title, and on the right Claude's activity, the post's platforms or the day. The rest is in
    /// the tooltip.
    private struct SessionLabel: View {
        @Environment(AppModel.self) private var app
        let s: SessionSummary
        let picked: Bool
        let ready: Bool
        let booked: [QueuedPost]
        let minute: Int // Relative ages and date labels can change even when the session didn't.

        var body: some View {
            SideRow(selected: picked) {
                HStack(spacing: 8) {
                    Group {
                        if s.published { SessionDot(kind: .live) }
                        else if !booked.isEmpty { SessionDot(kind: .scheduled) }
                        else if ready { SessionDot(kind: .ready) }
                        else { Color.clear }
                    }
                    .frame(width: 8)
                    Text(s.title).font(Theme.sans(13, picked ? .semibold : .regular)).lineLimit(1)
                        .foregroundStyle(s.published && !picked ? Theme.muted : Theme.ink)
                    Spacer(minLength: 6)
                    ClaudeActivity(chat: app.chats.existing(s.url),
                                   waiting: app.notices.contains { $0.session == s.url.standardizedFileURL },
                                   job: app.jobs.running(s.url))
                    Group {
                        if !booked.isEmpty {
                            let at = SessionList.next(booked)
                            HStack(spacing: 4) {
                                ForEach(booked.map(\.platform.name), id: \.self) { PlatformLogo(platform: $0, size: 11) }
                                Text(at == .distantFuture ? "No time" : SessionList.short(at))
                            }
                        } else if s.published {
                            PlatformLogos(posts: s.posts, size: 11)
                        } else {
                            Text(SessionList.age(s.createdAt))
                        }
                    }
                    .font(Theme.sans(11)).monospacedDigit().foregroundStyle(Theme.faint).lineLimit(1)
                    .fixedSize()
                }
                .frame(height: 18)
            }
            .help(SessionList.tip(s, ready: ready, booked: booked))
        }
    }

    // A click changes the highlight, not the sections, ordering, menus or drag targets.
    private struct SessionHighlight: View {
        @Environment(AppModel.self) private var app
        let library: Library
        let session: SessionSummary
        let ready: Bool
        let booked: [QueuedPost]

        var body: some View {
            let picked = app.board == nil && library.selectedSessions.contains(session.url)
            SessionLabel(s: session, picked: picked, ready: ready, booked: booked,
                         minute: Int(Date.now.timeIntervalSince1970 / 60))
        }
    }

    private func row(_ s: SessionSummary, ready: Bool, booked: [QueuedPost] = []) -> some View {
        SessionHighlight(library: library, session: s, ready: ready, booked: booked)
        .id(s.url)
        .onTapGesture { click(s.url); focused = true }
        .onDrag {
            dragging = s.url
            return NSItemProvider(object: s.url.path as NSString)
        }
        // In its own project the row takes the slot; dropped on another project's row, it moves there.
        .onDrop(of: [.text], delegate: SessionDrop(target: s.url, dragging: $dragging, over: $dropProject,
                                                   reorder: { library.moveSession($0, to: $1) },
                                                   moveIn: { moveIn($0, to: s.url.deletingLastPathComponent()) }))
        // The same rows as the session's ⋯ menu (SessionMenu); a picked row takes the selection.
        .takesContextMenu { [app, library] in
            let sel = app.board == nil ? library.selectedSessions : []
            return SessionMenu.rows(app: app, urls: sel.contains(s.url) ? sel : [s.url])
        }
    }

    /// Finder-style clicks: plain selects one, \u{2318} adds or removes, \u{21E7} selects a range.
    /// Several sessions are picked within one project; a click in another project opens that one.
    private func click(_ url: URL) {
        let mods = NSEvent.modifierFlags
        // A click on the session under a board brings it back.
        app.board = nil
        let same = library.project(of: url) == library.selectedProject
        if same, mods.contains(.command) {
            var sel = library.selectedSessions
            if sel.contains(url), sel.count > 1 { sel.remove(url) } else { sel.insert(url) }
            library.selectedSessions = sel
            anchor = url
        } else if same, mods.contains(.shift), let a = anchor,
                  let i = library.sessions.firstIndex(where: { $0.url == a }),
                  let j = library.sessions.firstIndex(where: { $0.url == url }) {
            library.selectedSessions = Set(library.sessions[min(i, j)...max(i, j)].map(\.url))
        } else {
            library.select(url)
            anchor = url
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let list = visible
        guard !list.isEmpty else { return .ignored }
        let current = anchor.flatMap { a in list.firstIndex(of: a) }
            ?? list.firstIndex { library.selectedSessions.contains($0) } ?? -step
        let next = list[min(max(current + step, 0), list.count - 1)]
        library.select(next)
        anchor = next
        return .handled
    }

    /// "Today 1:51 PM", "Yesterday 9:02 AM", "Sep 21 4:10 PM".
    /// "Today", "Yesterday", "Sep 21": the day only, for the sidebar.
    static func day(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }

    /// How old a session is, in as few letters as fit: "3h", "2d", "Sep 27".
    static func age(_ d: Date, now: Date = .now) -> String {
        let s = now.timeIntervalSince(d)
        if s < 3600 { return "\(max(1, Int(s / 60)))m" }
        if s < 86_400 { return "\(Int(s / 3600))h" }
        if s < 7 * 86_400 { return "\(Int(s / 86_400))d" }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "9:00 AM" today, "Tue 9:00 AM" this week, else "Oct 9".
    static func short(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: d).day, days > 0, days < 7 {
            return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }

    /// The row's tooltip: what no longer fits on its one line.
    static func tip(_ s: SessionSummary, ready: Bool, booked: [QueuedPost]) -> String {
        let state = s.published ? "Published" : !booked.isEmpty ? "Scheduled" : ready ? "Post ready" : "In progress"
        var parts = [s.title, "\(when(s.createdAt)) · \(s.takeCount) take\(s.takeCount == 1 ? "" : "s")", state]
        if let at = booked.compactMap(\.content.at).min() { parts.append("Goes out \(when(at))") }
        return parts.joined(separator: "\n")
    }

    static func when(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today \(time)" }
        if cal.isDateInYesterday(d) { return "Yesterday \(time)" }
        if cal.isDateInTomorrow(d) { return "Tomorrow \(time)" }
        return "\(d.formatted(.dateTime.month(.abbreviated).day())) \(time)"
    }
}

/// A project's line in the sidebar: a chevron that folds it, the name, the count, a + on hover.
/// Also the admin sidebar mod's `project_header` part (ModsShell.swift).
struct ProjectHeader: View {
    let name: String
    let count: Int
    let folded: Bool
    let waiting: Bool
    /// A dragged session hovers it: it would move here.
    var dropping = false
    let renaming: Bool
    @Binding var newName: String
    var naming: FocusState<Bool>.Binding
    let toggle: () -> Void
    let add: () -> Void
    let commit: () -> Void
    let cancel: () -> Void
    @State private var hover = false

    var body: some View {
        // A quiet label over its sessions (2026-10-03): the chevron shows on hover or when folded.
        HStack(spacing: 5) {
            if renaming {
                TextField("Project", text: $newName)
                    .textFieldStyle(.plain)
                    .nativeText(font: Theme.sans(12, .semibold))
                    .focused(naming)
                    .onSubmit(commit)
                    .onExitCommand(perform: cancel)
                    .onChange(of: naming.wrappedValue) { _, on in if !on { commit() } }
            } else {
                Text(name).nativeText(font: Theme.sans(12, .semibold), color: hover ? Theme.ink : Theme.muted).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Theme.faint)
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .opacity(hover || folded ? 1 : 0)
            }
            if waiting { Circle().fill(Theme.accent).frame(width: 6, height: 6).help("Something new in this project") }
            Spacer(minLength: 4)
            if hover && !renaming {
                Button(action: add) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20)
                }
                .buttonStyle(IconButtonStyle())
                .help("New session in \(name)")
            } else if folded {
                Text("\(count)").nativeText(font: Theme.sans(11.5), color: Theme.faint).monospacedDigit()
            }
        }
        .padding(.horizontal, 10).frame(height: 24)
        .background {
            if dropping {
                RoundedRectangle(cornerRadius: 7).fill(Theme.accentSoft)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1))
            }
        }
        .animation(Theme.motion, value: dropping)
        .contentShape(Rectangle())
        .onTapGesture { if !renaming { toggle() } }
        .onHover { hover = $0 }
    }
}

// MARK: - Detail

/// The full-window tabs opened so far, and the session they were opened in. Tabs of another
/// session never count: on a session switch the old set lived one more frame, so the new session
/// built every pane the old one had open (Assets, Sound, Post) and dropped them again. That made a
/// switch 200+ ms instead of under 100 (perf.txt, 2026-10-02).
struct KeptTabs: Equatable {
    var session: URL?
    var tabs: Set<String> = []

    func on(_ s: URL) -> Set<String> { s == session ? tabs : [] }

    mutating func open(_ tab: String, in s: URL?) {
        if s != session { session = s; tabs = [] }
        tabs.insert(tab)
    }
}

struct DetailView: View {
    @Environment(AppModel.self) var app
    var library: Library
    @ObservedObject var camera: CameraRecorder
    @ObservedObject var screen: ScreenRecorder
    @AppStorage("rightTab") private var rightTab = "script"
    @Environment(\.titleInset) private var titleInset
    @Environment(\.colorScheme) private var scheme
    /// The full-window tabs opened in this session so far. They stay mounted.
    @State private var opened = KeptTabs()
    /// The Record stage, once it has shown (it never leaves after that).
    @State private var recorderMounted = false
    /// The session whose script and takes the Record column holds. Under a full-window tab they
    /// are built a moment after the switch, not in the click: out of sight they cost a session
    /// switch 25-75 ms (2026-11-07). Record itself builds them at once.
    @State private var recordColumn: URL?

    /// The post tab takes the whole window. The camera and takes only distract while you write.
    private var postMode: Bool {
        rightTab == "post" && !app.isRecording && library.current != nil
            && !(library.selectedSessions.count > 1)
    }

    /// Tabs that hide the camera and the stage player for as long as they show. The same test as
    /// cover: Assets and Sound hid the camera but left it and the mic meter running (2026-10-11).
    private var stageCovered: Bool { cover != nil }

    private var writing: Bool { rightTab == "write" }

    /// Record: the docked chat does not take the script and takes column (2026-10-06). It shows
    /// on the Script tab instead.
    private var recordOnly: Bool { rightTab == "script" }

    /// Record with one session open, a script in it, and no welcome card over it: the notch opens
    /// by itself. No script, no notch (2026-10-08): an empty black panel over the camera only
    /// got in the way. Write one and it opens; clear it and the notch it opened goes again.
    /// Not before the first Record press opened it once (NotchPanel.armed).
    private var notchRecord: Bool {
        recordOnly && library.current != nil && !(library.selectedSessions.count > 1) && !Onboarding.shared.shown
            && !app.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let _ = Perf.body("DetailView")
        Group {
            if library.selectedSessions.count > 1 && !app.isRecording {
                BulkView(library: library).pagePanel().padding(.top, Chrome.bar)
            } else {
                recorder
            }
        }
        .onAppear { app.postView = postMode; app.stageCovered = stageCovered }
        .onChange(of: postMode) { _, on in app.postView = on }
        .onChange(of: stageCovered) { _, on in app.stageCovered = on }
        // A shot waiting on Record: another tab lets it go (and stays that tab).
        .onChange(of: rightTab) { _, tab in if tab != "script" && !app.isRecording { app.shot = nil } }
        .onChange(of: notchRecord, initial: true) { _, on in NotchPanel.shared.follow(record: on, app) }
        // A take that ran on while you left Record: the notch goes once it ends.
        .onChange(of: app.isRecording) { _, _ in NotchPanel.shared.follow(record: notchRecord, app) }
        // Another board (Plugins, Performance…) replaces this view: the notch goes too.
        .onDisappear { NotchPanel.shared.follow(record: false, app) }
    }

    /// Post always covers the stage. Assets and Sound cover it until you open a file:
    /// then the file plays on the stage and the list sits beside it.
    private var cover: String? {
        guard !app.isRecording, library.current != nil, !(library.selectedSessions.count > 1) else { return nil }
        return Self.covers(rightTab, previewing: app.preview != nil) ? rightTab : nil
    }

    /// The right column shows the script and the takes list (not Assets or Sound), with room
    /// below the takes for the chat button.
    private var belowTakes: Bool { cover == nil && rightTab != "assets" && rightTab != "sounds" }

    /// The Record stage is in the tree when it shows, or once it has shown (never removed then).
    nonisolated static func mountsRecorder(cover: String?, shown: Bool) -> Bool { shown || cover == nil }
    /// Whether the Record column shows the session's script and takes: always when you see it,
    /// and under a full-window tab once `recordColumnDelay` has passed in that session.
    nonisolated static func recordColumnBuilt(covered: Bool, built: URL?, session: URL) -> Bool {
        !covered || built == session
    }
    static let recordColumnDelay = Duration.milliseconds(600)

    nonisolated static func covers(_ tab: String, previewing: Bool) -> Bool {
        ["post", "storyboard", "broll", "write"].contains(tab) || (["assets", "sounds"].contains(tab) && !previewing)
    }

    private var recorder: some View {
        VStack(spacing: 0) {
            if let doc = library.current {
                SessionHeader(doc: doc)
                    .sheet(isPresented: Bindable(app).cleaningUp) { CleanupSheet(doc: doc) }
            } else {
                HStack(spacing: DS.Space.s12) {
                    Text("Home").font(Theme.sans(DS.FontSize.lg, .semibold))
                    if app.start.talking {
                        Spacer()
                        Button {
                            app.start.startOver()
                            app.start.focusToken += 1
                        } label: {
                            Label("New chat", systemImage: "square.and.pencil")
                                .font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.muted).padding(8)
                        }.buttonStyle(PressStyle())
                    } else {
                        if let project = library.selectedProject {
                            Text(project.lastPathComponent).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer()
                        ModeSwitcher(tab: Binding(get: { SessionMode.record.rawValue }, set: {
                            if let mode = SessionMode(rawValue: $0) { app.chooseMode(mode) }
                        }))
                    }
                }
                .padding(.leading, DS.Space.s20 + titleInset).padding(.trailing, DS.Space.s12)
                .frame(height: Chrome.bar).gesture(WindowDragGesture())
            }
            ZStack {
                // The recorder stays mounted under the cover: removing the camera preview
                // while the camera stops or starts deadlocks AVFoundation. It comes the first
                // time Record shows, not before: at a launch on a covering tab it was a third of
                // the first frame, and 180 of its framework loads (ZBenchLaunch, 2026-11-06).
                if Self.mountsRecorder(cover: cover, shown: recorderMounted) {
                    split
                        .pageFade(cover == nil)
                        .liveLayer(cover == nil)
                        .accessibilityHidden(cover != nil)
                        .onAppear { recorderMounted = true }
                }
                // A tab stays mounted once opened, hidden under the others: going back to it is
                // instant, with no rebuild, no rescan and no fade (2026-10-02). A new session
                // starts fresh.
                if let doc = library.current, cover != nil || !opened.on(doc.url).isEmpty {
                    let kept = opened.on(doc.url)
                    ChatSlot(hub: app.chats, doc: doc, active: cover != nil) {
                        VStack(spacing: 0) {
                            // One switch over the three Assets pages, so it stays put when you
                            // change page (2026-10-04: each page drew its own and it jumped).
                            if let c = cover, AssetsSwitch.pages.contains(c) {
                                AssetsSwitch()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 28).padding(.top, 20)
                                    .background(Theme.canvas)
                            }
                            ZStack {
                                // Under the pages as they cross-fade: never the Record stage and
                                // its camera between two tabs (2026-10-04).
                                Theme.canvas
                                ForEach(["storyboard", "write", "assets", "sounds", "broll", "post"], id: \.self) { k in
                                    if k == cover || kept.contains(k) { pane(k, doc) }
                                }
                            }
                        }
                    }
                    .id(doc.url)
                    .animation(.page) { $0.opacity(cover == nil ? 0 : 1) }
                    .liveLayer(cover != nil)
                    .accessibilityHidden(cover == nil)
                }
            }
            .pagePanel()
        }
        .overlay(alignment: .bottomTrailing) {
            if let doc = library.current, !app.isRecording {
                // Above the Assets footer bar, clear of its buttons. Under the script and takes it
                // sits in the room left below the takes (2026-10-14).
                ChatCorner(hub: app.chats, doc: doc, away: recordOnly && cover == nil)
                    .padding(.trailing, 26).padding(.bottom, belowTakes ? 22 : 60)
                    .transition(.opacity)
            }
        }
        // A file opened in Assets or Sound must not cover the camera in Record.
        .onChange(of: rightTab) { _, tab in
            if tab == "script" && !app.isRecording && app.pendingSeek == nil { app.preview = nil }
            if tab != "script" { app.chats.onRecord = false }
            // A hidden tab keeps its views: typing must not go on in its text field.
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: cover) { _, c in
            if let c { opened.open(c, in: library.current?.url) } else { recordColumn = library.current?.url }
        }
        .task(id: library.current?.url) {
            guard let u = library.current?.url, recordColumn != u else { return }
            if cover != nil { try? await Task.sleep(for: Self.recordColumnDelay) }
            if !Task.isCancelled { recordColumn = u }
        }
        .onChange(of: library.current?.url) { opened = KeptTabs(session: library.current?.url, tabs: cover.map { [$0] } ?? []) }
        // Nothing extra stays mounted while a take records.
        .onChange(of: app.isRecording) { _, on in if on { opened = KeptTabs() } }
    }

    private func pane(_ k: String, _ doc: SessionDoc) -> some View {
        Group {
            switch k {
            case "post": PostPane(doc: doc)
            case "storyboard": StoryboardPane(doc: doc)
            case "write": ScriptPage(doc: doc)
            case "assets": AssetsPane(doc: doc, wide: true)
            case "broll": BrollPane(doc: doc)
            default: SoundsPane(doc: doc, wide: true)
            }
        }
        .background(Theme.canvas)
        .pageFade(k == cover)
        .liveLayer(k == cover)
        .accessibilityHidden(k != cover)
        .environment(\.paneShown, k == cover)
    }

    private var split: some View {
            PersistentSplit(minLeft: 380, minRight: 320) {
                ZStack {
                    // Keep the camera layer attached while the capture session powers down.
                    RecordStage(library: library, camera: camera, screen: screen, rightTab: rightTab, visible: cover == nil && !app.atHome)
                        .liveLayer(!app.atHome).accessibilityHidden(app.atHome)
                }
            } right: {
                // Not under a full-window tab: that tab shows the chat, and a second copy out of
                // sight drew every streamed word twice.
                ChatSlot(hub: app.chats, doc: library.current, replace: true,
                         active: !app.isRecording && cover == nil && (!recordOnly || app.chats.onRecord)) {
                    if let doc = library.current {
                        // The column lists files only while one plays on the stage. Under a full-window
                        // tab it keeps the script and takes: before, it built a second copy of the
                        // tab out of sight, and Record rebuilt the script each time (2026-10-02).
                        VStack(spacing: 0) {
                            if rightTab == "assets" && cover == nil && !app.isRecording {
                                AssetsPane(doc: doc)
                            } else if rightTab == "sounds" && cover == nil && !app.isRecording {
                                SoundsPane(doc: doc)
                            } else if !Self.recordColumnBuilt(covered: cover != nil, built: recordColumn, session: doc.url) {
                                Theme.paper
                            } else {
                                RecordColumn(doc: doc, visible: cover == nil && app.board == nil)
                            }
                        }
                        .environment(\.colorScheme, app.lightsDown ? .dark : scheme)
                    } else if app.atHome {
                        // Under the start screen: no hidden script box that could take the keys.
                        Theme.paper
                    } else {
                        HomeScript()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Home takes the whole pane (2026-12-19): one field for what you want. Before, the start
            // panel had the left half and an empty script box the right. A pasted script still starts
            // a session (StartRouter.isScript).
            .overlay { if app.atHome { EmptySessionView(library: library) } }
    }

}

/// A quiet button in the record pill: muted, ink on a soft well when the pointer is over it.
struct PillGhostStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hover ? Theme.ink : Theme.muted)
            .background(Capsule().fill(hover ? Theme.hover : .clear))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .contentShape(Capsule())
            .onHover { hover = $0 }
            .animation(Theme.motion, value: hover)
    }
}

/// Shows while you record: a red pill with a slow pulse.
struct LivePill: View {
    var quiet = false
    var body: some View {
        HStack(spacing: 7) {
            // A layer animation: a SwiftUI one re-rendered the window every frame while recording.
            if quiet { Circle().fill(.white).frame(width: 7, height: 7) }
            else { LayerPulse(color: .white, low: 0.35).frame(width: 7, height: 7) }
            Text("REC").font(Theme.sans(12, .semibold))
        }
        .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 4)
        .background(Theme.danger.opacity(0.92), in: Capsule())
        .foregroundStyle(.white)
        .transition(.opacity.combined(with: .offset(y: -6)))
    }
}

/// The devices behind the pill's slider button: one quiet row each, like Control Center. Shape
/// is on the pill itself; the hints live in tooltips (the user, 2026-10-06: "pretty ugly").
/// A Takes menu since 2026-10-11: one list, a section each for camera, microphone and screen.
enum DevicePanel {
    @MainActor @MenuBuilder
    static func inputs(_ sources: [CaptureSource], selected: String?, icon: String,
                       choose: @escaping (String) -> Void) -> [MenuItem] {
        for d in sources.filter({ !$0.desk }) {
            MenuButton(d.name, icon: icon, checked: d.uniqueID == selected) { choose(d.uniqueID) }
        }
        let desks = sources.filter(\.desk)
        if !desks.isEmpty {
            MenuGroup("Desk View", detail: desks.first { $0.uniqueID == selected }?.name) {
                for d in desks {
                    MenuButton(d.name, icon: "deskview", checked: d.uniqueID == selected) { choose(d.uniqueID) }
                }
            }
        }
    }

    @MainActor @MenuBuilder
    static func cameraRows(mode: Mode, camera: CameraRecorder, wireless: Bool, choose: @escaping (String) -> Void,
                           wifi: @escaping () -> Void, reconnect: (() -> Void)?) -> [MenuItem] {
        if mode.hasCamera {
            inputs(camera.videoDevices, selected: wireless ? nil : camera.videoID, icon: "video", choose: choose)
            if !wireless, let reconnect { MenuButton("Connect Sony", icon: "wifi", detail: "Trusted Wi-Fi", action: reconnect) }
            MenuButton("Wi-Fi Camera…", icon: "wifi", detail: !wireless && reconnect == nil ? "Set up Sony" : "Settings",
                       checked: wireless, action: wifi)
        }
    }

    @MainActor @MenuBuilder
    static func rows(mode: Mode, camera: CameraRecorder, screen: ScreenRecorder, wifi: @escaping () -> Void,
                     reconnect: (() -> Void)? = nil) -> [MenuItem] {
        MenuLabel("Camera")
        cameraRows(mode: mode, camera: camera, wireless: false, choose: camera.chooseVideo, wifi: wifi, reconnect: reconnect)
        MenuLabel("Microphone")
        inputs(camera.audioDevices, selected: camera.audioID, icon: "mic", choose: camera.chooseAudio)
        MenuView("meter") {
            LevelMeter(meter: camera.meter, track: Theme.border, fill: Theme.live)
                .frame(height: 2).clipShape(Capsule())
                .padding(.leading, 33).padding(.trailing, 10).padding(.vertical, 4)
                .help("Microphone level")
        }
        if mode.hasScreen {
            MenuLabel("Screen")
            for d in screen.displays {
                MenuButton(d.name, icon: "display", checked: d == screen.display) { screen.choose(d) }
            }
            MenuView("screen-note") {
                Text("Takes hides itself from the screen file.").font(Theme.sans(11)).foregroundStyle(Theme.faint)
                    .padding(.leading, 33).padding(.trailing, 8).padding(.bottom, 4)
            }
        }
        MenuDivider()
        // Apps can't turn Portrait on: only the macOS Video Effects menu can. The row opens it
        // (Jeremy looked for a blur in Takes, 2026-10-06).
        MenuButton("Background blur", icon: "person.and.background.dotted",
                   detail: AVCaptureDevice.isPortraitEffectEnabled ? "On" : "Off") {
            AVCaptureDevice.showSystemUserInterface(.videoEffects)
        }
        MenuView("camera-on") { CameraOnRow(camera: camera) }
    }
}

/// "Camera on" with its switch, in the device menu: it follows the camera as it changes.
private struct CameraOnRow: View {
    @ObservedObject var camera: CameraRecorder
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
                .frame(width: 15)
            Text("Camera on").font(Theme.sans(13)).foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { !camera.paused }, set: { camera.setPaused(!$0) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(Theme.accent)
        }
        .padding(.horizontal, 8).frame(height: 30)
        .help("Off turns the camera light off. Record turns it back on.")
    }
}

/// Observes only the meter, so the 12 Hz level updates redraw this bar and nothing else.
struct LevelMeter: View {
    @ObservedObject var meter: MicMeter
    var track: Color = Theme.border
    var fill: Color = Theme.ink.opacity(0.55)
    var body: some View {
        let level = meter.level
        return
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle().fill(level > 0.9 ? Theme.danger : fill)
                    .frame(width: g.size.width * CGFloat(level))
            }
        }
    }
}

/// The Record tab's right column: the script, then the takes (board "record"). Its own view
/// (2026-11-15) so the board's picture draws the same code as the window.
struct RecordColumn: View {
    var doc: SessionDoc
    var visible = true
    var shotPreview: URL? = nil
    var shotTranscripts: [String: String] = [:]

    var body: some View {
        // Board "record" (2026-11-11): the script column is a native section.
        BoardSections(board: "record", available: ["record.script"], region: "column",
                      snapshots: { ["record.script": ["session": doc.url.path, "draft": doc.activeDraft]] }) { _ in ScriptPane(doc: doc) }
        // The rule over the takes and the room under them for the chat button are the board's
        // chrome now (BoardChromeTable, 2026-11-15): they go when a layout hides the takes. With
        // no takes there is neither, and the controls bar ends the column (2026-11-14).
        TakesList(doc: doc, visible: visible, shotPreview: shotPreview, shotTranscripts: shotTranscripts)
            .id(ObjectIdentifier(doc))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct TakesList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.boardShot) private var shot
    @Environment(\.takeRowsShotAnchor) private var shotAnchor
    var doc: SessionDoc
    var visible = true
    var shotPreview: URL? = nil
    var shotTranscripts: [String: String] = [:]
    @State private var dragging: Int?
    @State private var owner = UUID()
    @State private var editing: Int?
    @State private var editingRevision: UInt64 = 0
    @State private var nameEditor = TakeNameEditor()
    /// The right column can be about 270 pt wide (2026-10-14): rows then show icons, no transcript.
    @State private var compact = false

    var body: some View {
        let _ = Perf.body("TakesList")
        let ids = Self.sectionIDs(takes: !doc.meta.takes.isEmpty)
        let scope = scope()
        let source = BoardSnapshotSource(scope: scope, available: ids)
        BoardSections(board: "record", available: ids, region: "column", snapshotSource: source) { id in
            if let edit = app.resumedEdit, !app.captureFenced {
                // Keep the cut within reach after checking a source take.
                VStack(spacing: DS.Space.s4) {
                    if id == "record.takes" { list(.shipped) }
                    Button { app.jump(to: edit, at: 0) } label: {
                        HStack(spacing: DS.Space.s10) {
                            Image(systemName: "film")
                            Text(edit.deletingPathExtension().lastPathComponent).lineLimit(1)
                            Spacer()
                            Text("Edit").foregroundStyle(Theme.muted)
                        }
                        .font(Theme.sans(DS.FontSize.body, .medium))
                        .padding(DS.Space.s10)
                        .background(app.preview == edit ? Theme.accentSoft : Theme.paper, in: RoundedRectangle(cornerRadius: DS.Radius.r8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.horizontal, DS.Space.s16).padding(.bottom, DS.Space.s12)
                }
            } else if id == "record.takes" { list(.shipped) }
        }
    }

    nonisolated static let emptyLine = "No takes yet. Files land in the session folder as take-01-camera.mov, take-01-screen.mov, …"
    nonisolated static func sectionIDs(takes: Bool) -> [String] { [takes ? "record.takes" : "record.takes_empty"] }

    private func scope() -> TakeRowsScope {
        let active = visible && app.library.current === doc && app.board == nil
        let input = TakeRowsScope.Input(owner: owner, session: doc.url, metadata: doc.takeRevision,
                                        preview: shot == nil ? app.preview : shotPreview, epoch: app.captureEpoch, active: active)
        return TakeRowsScope(input: input, editing: {
                _ = editingRevision
                return editing != nil || nameEditor.hasFocus
            },
            current: {
                active && self.app.library.current === self.doc && self.app.board == nil
                    && self.doc.url == input.session && self.doc.takeRevision == input.metadata
                    && self.app.preview == input.preview && self.app.captureEpoch == input.epoch
            },
            snapshot: { Self.snapshot($0, doc: doc, preview: input.preview, recording: app.captureFenced) },
            original: { layout, allowed in AnyView(list(layout, allowed: allowed)) },
            parts: { keys, allowed in
                guard !keys.isEmpty else { return [:] }
                let groups = Dictionary(uniqueKeysWithValues: doc.takeGroups.prefix(50).map { ($0.number, $0.takes) })
                var views: [TakePartKey: AnyView] = [:]
                for key in keys {
                    guard let takes = groups[key.number], TakeRowIdentity(number: key.number, takes: takes) != nil else { continue }
                    let controls = TakeRowControls(app: app, doc: doc, number: key.number, takes: takes,
                                                   compact: compact, shot: shot != nil, shotPreview: shotPreview,
                                                   allowed: allowed)
                    let view: AnyView
                    switch key.part {
                    case .play:
                        guard let take = takes.first(where: { $0.kind == key.kind }) else { continue }
                        view = AnyView(controls.play(take))
                    case .star: view = AnyView(controls.star)
                    case .trash: view = AnyView(controls.trashButton)
                    }
                    views[key] = AnyView(view.buttonStyle(.borderless))
                }
                return views
            },
            measured: { compact = $0 < 470 })
    }

    /// What a mod reads as data.section, built only when that section is requested.
    static func snapshot(_ id: String, doc: SessionDoc, preview: URL?, recording: Bool) -> [String: Any]? {
        if id == "record.takes_empty" { return ["text": emptyLine, "session": doc.url.path] }
        guard id == "record.takes" else { return nil }
        Perf.body("TakeRows.snapshot")
        let groups = doc.takeGroups
        let rows = groups.prefix(50).map { g -> [String: Any] in
            let t = g.takes.first
            return ["number": g.number, "name": t?.name ?? NSNull(), "duration": t?.duration ?? NSNull(), "keeper": t?.keeper == true,
                    "script": t?.script ?? NSNull(), "hook": t?.hook ?? NSNull(), "shot": t?.shot ?? NSNull(),
                    "files": g.takes.map {
                        ["kind": $0.kind.rawValue, "file": $0.file, "path": doc.fileURL($0).path, "selected": doc.fileURL($0) == preview]
                    }]
        }
        return ["rows": rows, "count": groups.count, "session": doc.url.path, "recording": recording]
    }

    private func list(_ layout: TakeRowLayout, allowed: @escaping () -> Bool = { true }) -> some View {
        let groups = doc.takeGroups
        let hasScreen = doc.meta.takes.contains { $0.kind == .screen }
        let scrolls = groups.count > 4
        return Group {
            if scrolls {
                ScrollView { rows(groups, layout: layout, hasScreen: hasScreen, scrolls: true, allowed: allowed) }
                    .defaultScrollAnchor(shot == nil ? nil : shotAnchor, for: .initialOffset)
                    .frame(height: 150)
                    .modifier(BoardMark(kind: "part_viewport", id: "record.takes", board: "record"))
            } else {
                rows(groups, layout: layout, hasScreen: hasScreen, scrolls: false, allowed: allowed)
            }
        }
        .background(Theme.paper)
        .background {
            if shot == nil { TakeNameEditor.Anchor(editor: nameEditor) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { event in
            if nameEditor.owns(event.object) { editingRevision &+= 1 }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 470 } action: { compact = $0 }
    }

    private func rows(_ groups: [(number: Int, takes: [Take])], layout: TakeRowLayout, hasScreen: Bool,
                      scrolls: Bool, allowed: @escaping () -> Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element.number) { i, g in
                if i > 0 { Rule() }
                TakeRow(doc: doc, number: g.number, takes: g.takes, compact: compact, layout: layout, hasScreen: hasScreen,
                        scrolls: scrolls, shotPreview: shotPreview, shotTranscripts: shotTranscripts,
                        allowed: allowed,
                        focus: { focused in
                            if focused { editing = g.number }
                            else if editing == g.number { editing = nil }
                        })
                    .reorderable(g.number, dragging: $dragging) { if shot == nil { doc.moveTake($0, to: $1) } }
            }
        }
    }
}

struct TakeRow: View {
    @Environment(AppModel.self) var app
    @Environment(\.boardShot) private var shot
    var doc: SessionDoc
    let number: Int
    let takes: [Take]
    var compact = false
    var layout = TakeRowLayout.shipped
    var hasScreen = false
    var scrolls = false
    var shotPreview: URL? = nil
    var shotTranscripts: [String: String] = [:]
    var allowed: () -> Bool = { true }
    var focus: (Bool) -> Void = { _ in }
    @State private var name = ""
    @State private var hooks: [Hook] = []
    /// What the take says, from its transcript (Transcripts.swift).
    @State private var said: String?
    @FocusState private var editing: Bool

    private var stillOwnsName: Bool {
        TakeRowIdentity(number: number, takes: takes)?.matches(doc.meta.takes) == true
    }

    private var voiceFile: URL? {
        Transcripts.voiceTakes(takes).first.map(doc.fileURL)
    }

    private var controls: TakeRowControls {
        TakeRowControls(app: app, doc: doc, number: number, takes: takes, compact: compact, shot: shot != nil,
                        shotPreview: shotPreview, clipped: scrolls, allowed: allowed)
    }

    /// "Hook 2" while that hook is still in hooks.json, else "hook".
    private func hookLabel(_ text: String) -> String {
        hooks.firstIndex { $0.text == text }.map { "Hook \($0 + 1)" } ?? "hook"
    }

    var body: some View {
        let _ = Perf.body("TakeRow")
        let controls = controls
        let shownTranscript = shot == nil ? said : voiceFile.flatMap { shotTranscripts[$0.lastPathComponent] }
        HStack(spacing: compact ? 8 : 10) {
            parts(layout.leading, controls: controls)
            Text(String(format: "%02d", number)).font(Theme.mono(12, .medium)).foregroundStyle(Theme.accentInk)
                .fixedSize()
            TextField("Take \(number)", text: $name)
                .textFieldStyle(.plain)
                .font(Theme.sans(13, .medium))
                .frame(minWidth: compact ? 36 : 64, maxWidth: 200)
                .layoutPriority(1)
                .focused($editing)
                .onSubmit { commitName() }
                .onChange(of: editing) { _, focused in
                    if !focused && !app.isRecording { commitName() }
                    focus(focused)
                }
                // Typing saves the name; leaving the field renames the files too.
                .task(id: name) {
                    guard shot == nil else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled && stillOwnsName { doc.nameTake(number, name) }
                }
                .modifier(BoardMark(kind: "part", id: "take.name", board: "record", owner: "record.takes",
                                    key: "\(number)", clipped: scrolls))
                .disabled(app.isRecording)
                .help("Type a name. It saves as you type; the files get it when you leave the field.")
            Text((takes.first?.duration).map(SessionDoc.clock) ?? "–")
                .font(Theme.mono(12)).foregroundStyle(Theme.muted)
                .fixedSize()
            if let variant = takes.first?.script {
                Tag(text: variant, accent: true)
                    .help("Read from the variant “\(variant)”")
            }
            if let hook = takes.first?.hook {
                Tag(text: hookLabel(hook), accent: false)
                    .help("Opened with: \(hook)")
            }
            parts(layout.media, controls: controls, alignPlay: true)
            if !compact, let said = shownTranscript, !said.isEmpty {
                Text(said)
                    .font(Theme.sans(12)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.tail)
                    .layoutPriority(-1)
                    .help(said)
                    .takesContextMenu {
                        MenuButton("Copy transcript", icon: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(said, forType: .string)
                        }
                    }
            } else if shot == nil, !compact, let v = voiceFile, Transcripts.shared.waiting(v) {
                Text(Transcripts.shared.current == v.standardizedFileURL ? "Transcribing…" : "Waiting to transcribe")
                    .font(Theme.sans(12)).foregroundStyle(Theme.muted.opacity(0.7))
            }
            Spacer(minLength: 4)
            parts(layout.trailing, controls: controls)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .contentShape(Rectangle())
        .takesContextMenu { [controls] in controls.trashRow }
        .onAppear { name = takes.first?.name ?? "" }
        .onDisappear {
            guard shot == nil else { return }
            if name != (takes.first?.name ?? "") && stillOwnsName { doc.nameTake(number, name) }
            if editing { focus(false) }
        }
        .onAppear { hooks = HookStore.read(doc.url).hooks }
        .onChange(of: takes.first?.name) { _, n in name = n ?? "" }
        .task(id: shot == nil ? "\(Transcripts.shared.version) \(voiceFile?.path ?? "")" : "") {
            guard shot == nil, let v = voiceFile else { said = nil; return }
            said = await Task.detached(priority: .utility) { Transcript.text(for: v) }.value
        }
    }

    private func commitName() {
        if shot == nil && stillOwnsName { doc.renameTake(number, to: name) }
    }

    @ViewBuilder private func parts(_ parts: [TakeRowPart], controls: TakeRowControls,
                                    alignPlay: Bool = false) -> some View {
        ForEach(parts, id: \.self) { part in
            switch part {
            case .star: controls.star
            case .trash: controls.trashButton
            case .play:
                ForEach(takes) { controls.play($0) }
                // The native media lane keeps the screen button's place for alignment.
                if alignPlay, hasScreen, !takes.contains(where: { $0.kind == .screen }) {
                    Button {} label: {
                        if compact { Image(systemName: "display") } else { Label("Screen", systemImage: "play").lineLimit(1) }
                    }
                    .buttonStyle(BracketButtonStyle()).fixedSize().hidden()
                }
            }
        }
    }
}

/// The native controls used by a take row.
@MainActor struct TakeRowControls {
    let app: AppModel
    let doc: SessionDoc
    let number: Int
    let takes: [Take]
    let compact: Bool

    let shot: Bool
    let shotPreview: URL?
    var clipped = false
    let allowed: () -> Bool
    private let identity: TakeRowIdentity?
    private let revision: UInt64
    private let epoch: UInt64
    private let session: URL

    init(app: AppModel, doc: SessionDoc, number: Int, takes: [Take], compact: Bool,
         shot: Bool = false, shotPreview: URL? = nil, clipped: Bool = false, allowed: @escaping () -> Bool = { true }) {
        self.app = app
        self.doc = doc
        self.number = number
        self.takes = takes
        self.compact = compact
        self.shot = shot
        self.shotPreview = shotPreview
        self.clipped = clipped
        self.allowed = allowed
        identity = TakeRowIdentity(number: number, takes: takes)
        revision = doc.takeRevision
        epoch = app.captureEpoch
        session = doc.url
    }

    private func eligible(captureSensitive: Bool) -> Bool {
        !shot && allowed() && app.library.current === doc && doc.url == session
            && (!captureSensitive || (!app.captureFenced && app.captureEpoch == epoch))
    }

    func trash() { trash { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) } }

    func trash(move: (URL) throws -> Void) {
        guard eligible(captureSensitive: true), let identity else { return }
        let moved = doc.trashTake(identity, revision: revision, move: move)
        if let preview = app.preview, moved.contains(preview) { app.preview = nil }
    }

    func toggleStar() {
        guard eligible(captureSensitive: false), let identity else { return }
        _ = doc.withCurrentTake(identity, revision: revision) { doc.toggleKeeper(number) }
    }

    func select(_ take: Take) { withFile(take) { app.preview = $0 } }

    private func withFile(_ take: Take, _ action: (URL) -> Void) {
        guard eligible(captureSensitive: true), let identity, takes.contains(take) else { return }
        _ = doc.withCurrentTake(identity, revision: revision) {
            let file = doc.fileURL(take)
            if FileManager.default.fileExists(atPath: file.path) { action(file) }
        }
    }

    private var preview: URL? { shot ? shotPreview : app.preview }

    private func mark(_ part: TakeRowPart, kind: TakeKind? = nil) -> BoardMark {
        BoardMark(kind: "part", id: part.rawValue, board: "record", owner: "record.takes",
                  key: kind.map { "\(number):\($0.rawValue)" } ?? "\(number)", clipped: clipped)
    }

    /// The take's Trash row, last in each of its right-click menus.
    var trashRow: [MenuItem] {
        MenuButton("Move take to Trash", icon: "trash", enabled: !app.captureFenced, danger: true, action: trash).items
    }

    var star: some View {
        let keeper = takes.first?.keeper == true
        return Button(action: toggleStar) {
            Image(systemName: keeper ? "star.fill" : "star").foregroundStyle(keeper ? Theme.accent : Theme.muted)
        }
        .help("Mark as keeper")
        .modifier(mark(.star))
    }

    func play(_ t: Take) -> some View {
        let url = doc.fileURL(t)
        return Button { select(t) } label: {
            if compact {
                Image(systemName: t.kind == .screen ? "display" : preview == url ? "video.fill" : "video")
            } else {
                Label(t.kind == .camera ? "Camera" : "Screen", systemImage: preview == url ? "play.fill" : "play")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
            }
        }
        .buttonStyle(BracketButtonStyle(active: preview == url))
        // In a narrow column "Camera" broke into "Camer / a" (2026-10-14): the transcript
        // gives way first.
        .fixedSize()
        .disabled(app.captureFenced)
        .help("Play the \(t.kind == .camera ? "camera" : "screen") video: \(t.file)")
        .takesContextMenu { [trashRow] in
            MenuButton("Open in QuickTime", icon: "play.rectangle") {
                withFile(t) { NSWorkspace.shared.openSoon($0) }
            }
            MenuButton("Reveal in Finder", icon: "folder") {
                withFile(t) { NSWorkspace.shared.revealSoon([$0]) }
            }
            MenuDivider()
            trashRow
        }
        .modifier(mark(.play, kind: t.kind))
    }

    var trashButton: some View {
        Button(action: trash) { Image(systemName: "trash").foregroundStyle(Theme.muted) }
            .help("Move take to Trash")
            .disabled(app.captureFenced)
            .modifier(mark(.trash))
    }
}

/// Shown in the script pane when no session is open.
struct HomeScript: View {
    @Environment(AppModel.self) private var app
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Main").font(Theme.sans(DS.FontSize.body, .semibold)).foregroundStyle(Theme.accentInk)
                .padding(.horizontal, DS.Space.s12).padding(.vertical, DS.Space.s6)
                .background(Theme.accentSoft, in: Capsule()).padding(DS.Space.s12)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft)
                    .font(Theme.sans(DS.FontSize.displayMd)).scrollContentBackground(.hidden)
                    .onChange(of: draft) { _, value in app.startFromHome(text: value) }
                if draft.isEmpty {
                    VStack(alignment: .leading, spacing: DS.Space.s16) {
                        Text("Paste your script here…").font(Theme.sans(DS.FontSize.displayMd))
                            .foregroundStyle(Theme.muted).allowsHitTesting(false)
                        Button { app.startFromHome(ask: true) } label: {
                            Label("Ask Takes to draft it", systemImage: "text.bubble")
                        }
                        .buttonStyle(.plain).font(Theme.sans(DS.FontSize.body, .medium)).foregroundStyle(Theme.accentInk)
                    }
                    .padding(DS.Space.s6)
                }
            }
            .padding(.horizontal, DS.Space.s24).padding(.top, DS.Space.s20)
            Divider()
            ScriptControls(onRecord: nil)
                .overlay(alignment: .trailing) {
                    Button { app.startFromHome(ask: true) } label: {
                        Mascot(size: DS.Space.s32).padding(DS.Space.s4).background(Theme.accent, in: Circle())
                    }.buttonStyle(.plain).help("Ask Takes").padding(.trailing, DS.Space.s12)
                }
        }
        .background(Theme.paper)
        .disabled(app.captureFenced)
    }
}

struct EmptySessionView: View {
    @Environment(AppModel.self) var app
    var library: Library
    @State private var last: SessionView.Draft?
    private var flow: Onboarding { .shared }
    @AppStorage(Plugins.removedKey) private var removed = ""

    private var checkIn: AnyView? {
        _ = removed
        guard Plugins.isInstalled("consistency") else { return nil }
        let camp = Basecamp.shared(library.root)
        guard camp.round?.dismissed == false else { return nil }
        return AnyView(BasecampView(camp: camp, library: library, home: true))
    }

    var body: some View {
        let _ = Perf.body("EmptySessionView")
        let sessions = library.projects.flatMap { library.grouped[$0.url] ?? [] }
        StartPanel(last: last?.session.title, lastPath: last?.session.url.path,
                   video: last?.video, importing: flow.importing, importError: flow.importError,
                   flow: app.start, sessionURLs: Set(sessions.map { $0.url.standardizedFileURL }),
                   micOff: app.isRecording, toast: { app.show(toast: $0) },
                   // A plugin's part at the top (2026-11-06, the admin Mods slot "home").
                   top: Plugins.slot("home", open: { app.follow($0) }), checkIn: checkIn,
                   record: { app.chooseMode(.record) },
                   importFootage: { flow.chooseVideo(app: app, fromHome: true) },
                   mascot: Mascot(size: 64, artwork: flow.mascot))
            .environment(\.openURL, ChatReply.links(app))
            .onAppear { app.wireStart() }
            .task(id: sessions) {
                let work = Task.detached(priority: .userInitiated) { (SessionView.latest(sessions), StartVideos.load(sessions)) }
                let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { last = result.0; app.start.videos = result.1 }
            }
    }
}

/// The start panel: the mascot and one question, the field for the answer, and your videos to continue
/// (2026-12-19; before, Record and a "Continue editing" card). After you send, the thread takes the hero's place.
/// Its three parts are named sections (2026-11-11, board "start"), so a mod can hide, move or redraw them live.
struct StartPanel: View {
    var last: String?
    /// The last session's folder, for a mod's open_session.
    var lastPath: String? = nil
    var video: URL?
    var importing = false
    var importError: String?
    /// The field and what came of its message (Start.swift). A test gets a new one, with no videos.
    var flow = StartFlow()
    var sessionURLs: Set<URL> = []
    var micOff = false
    var toast: (String) -> Void = { _ in }
    var top: AnyView? = nil
    var checkIn: AnyView? = nil
    var record: () -> Void = {}
    var importFootage: () -> Void = {}
    var mascot = Mascot(size: 64)
    /// A picture test: the agent card's models with no agent on this Mac.
    var previewModels: [ChatModel]? = nil

    static let title = "What’s on your mind?"
    static let hint = "Ask a question or tell me what you want to make."
    /// The welcome artwork and question.
    static let heroHeight: CGFloat = 148
    /// The sections on screen, in Takes's order. All are in the middle: the foot is for a layout that wants it.
    nonisolated static func sectionIDs(last: Bool) -> (middle: [String], foot: [String]) {
        (["start.hero", "start.actions"] + (last ? ["start.continue"] : []), [])
    }
    /// The videos under the field: those with a picture. With none, the last session alone.
    private var shown: [StartVideo] {
        let pictured = flow.videos.filter { $0.picture != nil }
        if !pictured.isEmpty { return pictured }
        if let first = flow.videos.first { return [first] }
        return last.map { [StartVideo(url: URL(fileURLWithPath: lastPath ?? "/"), title: $0, picture: video)] } ?? []
    }
    private func snapshots(for ids: [String]) -> [String: [String: Any]] {
        let session: [String: Any] = ["title": last ?? NSNull(), "path": lastPath ?? NSNull()]
        return Dictionary(uniqueKeysWithValues: ids.map { id in
            switch id {
            case "start.hero": (id, ["title": Self.title, "hint": Self.hint, "last": session])
            case "start.actions": (id, ["record_key": "⌘R", "new_key": "⌘N", "last": session])
            default: (id, ["label": "Continue a video", "title": last ?? NSNull(), "path": lastPath ?? NSNull(),
                           "videos": shown.map { ["title": $0.title, "path": $0.url.path, "status": $0.status] }])
            }
        })
    }

    @Environment(\.boardLayouts) private var layouts
    @Environment(\.boardShot) private var shot

    var body: some View {
        let preview = flow.preview
        let ids = Self.sectionIDs(last: !flow.talking && (last != nil || !flow.videos.isEmpty))
        let routing = BoardRouting.start
        let plan = routing.resolve(board: "start", offered: ids.middle + ids.foot,
                                   active: Set(routing.hosts), layout: layouts.of("start"))
        let _ = shot?.offer("start", plan.offered)
        let _ = shot?.plans.updateValue(plan, forKey: "start")
        GeometryReader { geo in
            let narrow = geo.size.width < 820
            let clip = flow.talking ? preview.clip : nil
            let showing = clip != nil && !preview.collapsed && (!narrow || preview.expanded)
            let pane = min(geo.size.width * 0.94, narrow ? 380 : min(455, max(300, geo.size.width * 0.36)))
            ZStack(alignment: .trailing) {
                VStack(spacing: 0) {
                    if let clip, !showing { StartPreviewStrip(clip: clip, preview: preview) }
                    VStack(spacing: flow.talking ? 0 : 24) {
                        if !flow.talking, let top { top.frame(maxWidth: .infinity, alignment: .leading) }
                        if !flow.talking { Spacer(minLength: 0) }
                        host("middle", plan: plan)
                        if !flow.talking { Spacer(minLength: 0) }
                        host("foot", plan: plan)
                    }
                    .environment(\.boardPlan, plan)
                    .frame(maxWidth: flow.talking ? 760 : 640, maxHeight: .infinity)
                    .padding(.horizontal, geo.size.width < 600 ? 14 : 32)
                    .padding(.bottom, geo.size.height < 500 ? 12 : 32)
                    .padding(.top, flow.talking ? 0 : 16)
                    .frame(maxWidth: .infinity)
                }
                .padding(.trailing, showing && !narrow ? pane : 0)
                if let clip, showing {
                    if narrow { Color.black.opacity(0.18).onTapGesture { preview.expanded = false } }
                    StartVideoPane(clip: clip, preview: preview).id(clip.file).frame(width: pane)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.paper)
    }

    private func host(_ name: String, plan: BoardPlan) -> some View {
        let ids = plan.children[name] ?? []
        let spacing = BoardChrome.boards["start"]?.regions[name]?.spacing.first ?? 0
        return BoardRegion(board: "start", name: name, resolved: !ids.isEmpty) {
            VStack(spacing: spacing) {
                BoardSections(board: "start", available: ids,
                              snapshotSource: BoardSnapshotSource { snapshots(for: ids) }) { section($0) }
            }
        }
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "start.hero":
            if flow.talking {
                VStack(spacing: 0) {
                    StartNimo(mood: StartNimo.mood(flow.stage, chat: flow.chat?.mood),
                              tool: flow.chat?.mood == .working ? flow.chat?.messages.last?.text : nil,
                              win: flow.chat?.celebration.current)
                        .padding(.top, 12).zIndex(1)
                    StartThreadRoom(sent: flow.chat?.sent ?? 0) {
                        StartThread(flow: flow, sessionURLs: sessionURLs)
                            .padding(.top, 20).padding(.bottom, 12)
                    }
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [Theme.paper, Theme.paper.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 18).allowsHitTesting(false)
                    }
                }
            } else if let checkIn { checkIn }
            else {
                VStack(spacing: 0) {
                    Mascot(size: 64, artwork: mascot.artwork).accessibilityHidden(true)
                    Text(Self.title)
                        .font(Theme.display(30)).foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center).padding(.top, 14)
                    Text(Self.hint)
                        .font(Theme.sans(14)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).padding(.top, 6)
                }
                .frame(minHeight: Self.heroHeight, alignment: .bottom)
            }
        case "start.actions":
            VStack(spacing: DS.Space.s8) {
                StartField(flow: flow, micOff: micOff, importing: importing, record: record, importFootage: importFootage, toast: toast,
                           previewModels: previewModels)
                if let importError { Text(importError).font(Theme.sans(DS.FontSize.sm)).foregroundStyle(Theme.muted) }
            }
        case "start.continue":
            StartContinue(flow: flow, videos: shown)
        default: EmptyView()
        }
    }
}

struct HoverRowStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: Theme.radius)
                .fill(configuration.isPressed ? Theme.accentSoft : hover ? Theme.surface : .clear))
            .onHover { hover = $0 }
    }
}

struct BulkView: View {
    var library: Library
    @State private var note: String?
    @State private var stats = BulkStats()

    struct BulkStats: Equatable {
        var takes = 0, starred = 0, unstarred = 0, bytes: Int64 = 0
        var empty: Set<URL> = []
    }

    var body: some View {
        let urls = library.selectedSessions
        let picked = library.sessions.filter { urls.contains($0.url) }
        let others = library.projects.filter { $0.url != library.selectedProject }
        ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Named sections (2026-11-11, board "bulk"); the two cards share the row between.
                    let ids = Self.sectionIDs(empty: stats.empty.count == picked.count && !picked.isEmpty)
                    let snap = { sectionSnapshots(picked, others) }
                    BoardSections(board: "bulk", available: ids.top, region: "top", snapshots: snap) { section($0, picked, others) }
                    // Not built when a layout hides both cards: the empty row took a spacing (2026-11-15).
                    BoardRegion(board: "bulk", name: "cards") {
                        HStack(alignment: .top, spacing: 16) {
                            BoardSections(board: "bulk", available: ids.cards, snapshots: snap) { section($0, picked, others) }
                        }
                    }
                    BoardSections(board: "bulk", available: ids.foot, region: "foot", snapshots: snap) { section($0, picked, others) }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 36).padding(.vertical, 40)
                .frame(maxWidth: .infinity)
        }
        .background(Theme.surface)
        .task(id: urls) { await refresh() }
    }

    nonisolated static func sectionIDs(empty: Bool) -> (top: [String], cards: [String], foot: [String]) {
        (empty ? ["bulk.header", "bulk.empty"] : ["bulk.header"], ["bulk.selected", "bulk.actions"], ["bulk.note"])
    }

    nonisolated static let noteLine = "Everything goes to the macOS Trash, so you can get it back."

    /// What a mod reads as data.section, built only when a mod asks for it.
    private func sectionSnapshots(_ picked: [SessionSummary], _ others: [Project]) -> [String: [String: Any]] {
        let paths = picked.map(\.url.path)
        let rows = picked.prefix(50).map { s -> [String: Any] in
            ["title": s.title, "path": s.url.path, "created": ISO8601DateFormatter().string(from: s.createdAt), "takes": s.takeCount]
        }
        return [
            "bulk.header": ["count": picked.count, "summary": summary(picked), "takes": stats.takes, "starred": stats.starred, "bytes": stats.bytes],
            "bulk.empty": ["count": picked.count, "empty": stats.empty.map(\.path).sorted()],
            "bulk.selected": ["rows": rows, "count": picked.count],
            "bulk.actions": ["paths": paths, "projects": others.map { ["name": $0.name, "path": $0.url.path] },
                             "unstarred": stats.unstarred, "count": picked.count],
            "bulk.note": ["text": note ?? Self.noteLine],
        ]
    }

    @ViewBuilder private func section(_ id: String, _ picked: [SessionSummary], _ others: [Project]) -> some View {
        let urls = library.selectedSessions
        switch id {
        case "bulk.header": header(picked)
        case "bulk.empty": emptyBanner(picked.count)
        case "bulk.selected":
                        card("01", "selected") {
                            ForEach(picked) { s in sessionRow(s) }
                        }
        case "bulk.actions":
                        card("02", "actions") {
                            TakesMenuButton {
                                actionLabel("folder", "Move to Project",
                                            others.isEmpty ? "Create another project first" : "Keeps every file and script")
                            } content: {
                                for p in others {
                                    MenuButton(p.name, icon: "folder") { library.moveSessions(urls, to: p.url) }
                                }
                            }
                            .disabled(others.isEmpty)
                            action("star.slash", "Keep Only Starred Takes",
                                   stats.unstarred == 0 ? "Every take has a star" : "Trash \(stats.unstarred) take\(stats.unstarred == 1 ? "" : "s") without a star") {
                                let n = library.trashNonKeepers(urls)
                                note = "Moved \(n) take\(n == 1 ? "" : "s") to the Trash."
                                Task { await refresh() }
                            }
                            .disabled(stats.unstarred == 0)
                            action("magnifyingglass", "Show in Finder", "Select the folders in Finder") { library.reveal(urls) }
                            Rule().padding(.vertical, 2)
                            action("trash", "Move to Trash", "\(picked.count) sessions · ⌘⌫", destructive: true) {
                                library.trashSessions(urls)
                            }
                            .keyboardShortcut(.delete, modifiers: .command)
                        }
        case "bulk.note":
                    Text(note ?? Self.noteLine)
                        .font(Theme.sans(12)).foregroundStyle(Theme.muted)
                        .builderBorder()
        default: EmptyView()
        }
    }

    private func header(_ picked: [SessionSummary]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(number: "00", text: "selection")
            (Text("\(picked.count) sessions. ").foregroundStyle(Theme.ink)
             + Text("One move.").foregroundStyle(Theme.accent))
                .font(Theme.display(42))
            Text(summary(picked)).font(Theme.mono(12)).foregroundStyle(Theme.muted)
        }
    }

    private func summary(_ picked: [SessionSummary]) -> String {
        var parts = ["\(stats.takes) take\(stats.takes == 1 ? "" : "s")"]
        if stats.starred > 0 { parts.append("\(stats.starred) starred") }
        parts.append(ByteCountFormatter.string(fromByteCount: stats.bytes, countStyle: .file))
        let dates = picked.map(\.createdAt)
        if let lo = dates.min(), let hi = dates.max() {
            let f = Date.FormatStyle(date: .abbreviated, time: .omitted)
            parts.append(Calendar.current.isDate(lo, inSameDayAs: hi) ? lo.formatted(f) : "\(lo.formatted(f)) – \(hi.formatted(f))")
        }
        return parts.joined(separator: " · ")
    }

    private func emptyBanner(_ n: Int) -> some View {
        HStack(spacing: 12) {
            Text(n == 1 ? "This session has no takes." : "None of these sessions has a take.")
                .font(Theme.sans(13, .medium))
            Spacer()
            Button("Trash \(n) Empty Session\(n == 1 ? "" : "s")") { library.trashSessions(stats.empty) }
                .buttonStyle(AccentButtonStyle(kind: .solid))
        }
        .padding(.vertical, 10).padding(.trailing, 10)
        .builderBorder()
        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: Theme.radius))
    }

    private func card<C: View>(_ number: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(number: number, text: title)
                .padding(.horizontal, 8).padding(.bottom, 6)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 10)
    }

    private func sessionRow(_ s: SessionSummary) -> some View {
        HStack(spacing: 10) {
            Button { library.selectedSessions = [s.url] } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).font(Theme.sans(13, .medium)).lineLimit(1)
                    Text("\(s.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(s.takeCount) take\(s.takeCount == 1 ? "" : "s")")
                        .font(Theme.mono(10.5)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open only this session")
            Button { library.selectedSessions.remove(s.url) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
                .help("Remove from selection")
        }
        .padding(8)
        .background(HoverBackground())
    }

    private func actionLabel(_ icon: String, _ title: String, _ detail: String, destructive: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(destructive ? Theme.danger : Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.sans(13, .medium))
                    .foregroundStyle(destructive ? Theme.danger : Theme.ink)
                Text(detail).font(Theme.sans(11.5)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(8)
        .contentShape(Rectangle())
    }

    private func action(_ icon: String, _ title: String, _ detail: String, destructive: Bool = false,
                        _ run: @escaping () -> Void) -> some View {
        Button(action: run) { actionLabel(icon, title, detail, destructive: destructive) }
            .buttonStyle(HoverRowStyle())
    }

    /// Counts on a background thread: the size walk visits every file of every picked session,
    /// and blocked the click that selected them (2026-10-01).
    private func refresh() async {
        let urls = library.selectedSessions
        let s = await Task.detached(priority: .userInitiated) { Self.count(urls) }.value
        guard !Task.isCancelled, urls == library.selectedSessions else { return }
        stats = s
    }

    nonisolated private static func count(_ urls: Set<URL>) -> BulkStats {
        var s = BulkStats()
        for u in urls {
            let takes = Store.readMeta(u)?.takes ?? []
            let groups = Dictionary(grouping: takes, by: \.number)
            s.takes += groups.count
            s.starred += groups.values.filter { $0.contains(where: \.keeper) }.count
            s.unstarred += Set(takes.filter { !$0.keeper }.map(\.number)).count
            if takes.isEmpty { s.empty.insert(u) }
            if let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let f as URL in e { s.bytes += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            }
        }
        return s
    }
}

/// Hover highlight for rows that hold their own buttons. The hover lives here, not in the list: a
/// list's hover state redrew the whole list each time a row passed under the pointer (2026-10-22).
struct HoverBackground: View {
    var fill = Theme.surface
    var radius = Theme.radius
    var style: RoundedCornerStyle = .circular
    /// Filled without the pointer too (an open row, the picked one).
    var on = false
    var onFill: Color? = nil
    @State private var hover = false
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: style)
            .fill(on ? onFill ?? fill : hover ? fill : .clear)
            .onHover { hover = $0 }
    }
}

/// A small dark label that floats over the video.
/// In the sidebar, after a session's title: Claude is working in it (a ring), or left something
/// to look at there (an orange dot: a reply, or a file it wanted to show).
struct ClaudeActivity: View {
    let chat: ClaudeChat?
    let waiting: Bool
    /// A job runs in the session (Jobs.swift): the ring shows also while the chat is idle.
    var job = false
    var body: some View {
        if let chat { Live(chat: chat, waiting: waiting, job: job) }
        else if job { Self.ring }
        else if waiting { Self.dot.help("Takes has something to show you here") }
    }

    static var ring: some View {
        LayerSpinner(color: Theme.faint, lineWidth: 1.5, inset: 0, length: 0.3)
            .frame(width: 9, height: 9)
            .help("Takes is working in this session")
    }

    static var dot: some View { Circle().fill(Theme.accent).frame(width: 7, height: 7) }

    private struct Live: View {
        var chat: ClaudeChat
        let waiting: Bool
        var job = false
        var body: some View {
            Group {
                if chat.running || job {
                    ClaudeActivity.ring
                } else if waiting || chat.unread {
                    ClaudeActivity.dot.help(waiting ? "Takes has something to show you here" : "Takes replied")
                }
            }
            .transition(.opacity)
            .animation(Theme.motion, value: chat.running)
        }
    }
}

/// Top of the stage: a file a chat in another session wanted to show. Waits for a click.
struct NoticePill: View {
    @Environment(AppModel.self) var app
    let notice: AgentNotice
    var body: some View {
        // A session in another project is not in the sidebar list: read its title from disk.
        let title = notice.session.flatMap { s in
            app.library.sessions.first { $0.url.standardizedFileURL == s }?.title ?? Store.readMeta(s)?.title
        }
        let more = app.notices.count - 1
        NoticePillFace(text: (title.map { "\($0) · " } ?? "") + notice.path.lastPathComponent
                      + (more > 0 ? "  +\(more)" : ""), show: { app.show(notice) },
                       dismiss: { app.notices.removeAll() })
    }
}

struct NoticePillFace: View {
    let text: String
    var show: () -> Void = {}
    var dismiss: () -> Void = {}

    var body: some View {
        HStack(spacing: 2) {
            Button(action: show) {
                StagePill(text: text, icon: "sparkle", accent: true)
            }
            .buttonStyle(.plain)
            .help("Takes wants to show you this. Click to go there.")
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// The header's middle: a file a chat wants the user to see, as a card with its picture
/// (2026-10-04: a pill of raw file names on the stage covered the stage's own buttons).
/// It floats on the middle of the window, over the header row (SessionHeader). Waits for a click.
struct HeaderNotice: View {
    @Environment(AppModel.self) var app
    let session: URL?

    var body: some View {
        ZStack {
            if let n = app.notice(for: session), !app.isRecording {
                NoticeCard(notice: n, here: n.session == session?.standardizedFileURL, more: app.notices.count - 1)
                    .id(n.id)
                    .transition(.opacity.combined(with: .offset(y: -8)).combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(Theme.spring, value: app.notices)
    }
}

private struct NoticeCard: View {
    @Environment(AppModel.self) var app
    let notice: AgentNotice
    let here: Bool
    let more: Int
    @State private var thumb: NSImage?

    var body: some View {
        let d = AgentNotice.describe(notice.path, session: notice.session)
        // A session in another project is not in the sidebar list: read its title from disk.
        let from = here ? nil : notice.session.flatMap { s in
            app.library.sessions.first { $0.url.standardizedFileURL == s }?.title ?? Store.readMeta(s)?.title
        }
        NoticeCardBody(what: d.what, detail: [from ?? "", d.name].filter { !$0.isEmpty }.joined(separator: " · "),
                       icon: Self.icon(notice.path, d.what), thumb: thumb, more: more,
                       show: { app.show(notice) },
                       dismiss: { app.notices.removeAll { $0.id == notice.id } })
            .task(id: notice.path) { thumb = await Self.picture(notice.path) }
    }

    static func icon(_ path: URL, _ what: String) -> String {
        if what.hasPrefix("Script") { return "doc.text" }
        if what.hasPrefix("Storyboard") { return "rectangle.split.3x1" }
        if what.hasPrefix("Post") { return "text.bubble" }
        if what == "Session" || what == "Project" || what == "Folder" { return "folder" }
        switch Asset.kind(of: path) {
        case .video: return "play.rectangle.fill"
        case .image: return "photo"
        case .audio: return "waveform"
        case .other: return "sparkle"
        }
    }

    /// A frame of a video, or the image itself. Nothing for other files: they get an icon.
    static func picture(_ url: URL) async -> NSImage? {
        guard [.video, .image].contains(Asset.kind(of: url)),
              let at = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let a = Asset(url: url, group: "", name: url.lastPathComponent, size: Int64(at.fileSize ?? 0),
                      modified: at.contentModificationDate ?? .distantPast)
        return await Thumbs.shared.image(a)
    }
}

/// The card itself, without the app: the brand snapshot renders it too.
struct NoticeCardBody: View {
    let what: String
    let detail: String
    let icon: String
    var thumb: NSImage? = nil
    var more = 0
    var show: () -> Void = {}
    var dismiss: () -> Void = {}
    @State private var hover = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: show) {
                HStack(spacing: 10) {
                    picture
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            Text("\(what) is ready").font(Theme.sans(12.5, .semibold)).foregroundStyle(Theme.ink)
                        }
                        if !detail.isEmpty {
                            Text(detail).font(Theme.sans(11.5)).foregroundStyle(Theme.muted)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: 240, alignment: .leading)
                    Text("Show").font(Theme.sans(11.5, .semibold)).foregroundStyle(hover ? .white : Theme.accentInk)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(hover ? Theme.accent : Theme.accentSoft, in: Capsule())
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Theme.motion) { hover = h } }
            .help(more > 0 ? "Takes wants to show you this. Click to go there. \(more) more after it."
                           : "Takes wants to show you this. Click to go there.")
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.faint)
                    .frame(width: 22, height: 22).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(6).padding(.trailing, 2)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.paper)
            .shadow(color: Theme.shadow, radius: 10, y: 4))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(hover ? Theme.accent.opacity(0.45) : Theme.border))
        // More waiting: a second card peeks out under this one.
        .background(alignment: .bottom) {
            if more > 0 {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.paper)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
                    .frame(height: 20).padding(.horizontal, 10).offset(y: 5)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accentSoft)
            if let thumb {
                Image(nsImage: thumb).resizable().scaledToFill()
            } else {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accentInk)
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if more > 0 {
                Text("+\(more)").font(Theme.sans(9.5, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                    .background(Theme.accent, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.paper, lineWidth: 1.5))
                    .offset(x: 6, y: -6)
            }
        }
    }
}

struct StagePill: View {
    let text: String
    let icon: String?
    var accent = false

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon) }
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(Theme.sans(12, .medium))
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(accent ? Theme.accent : Color(nsColor: Theme.stageNS).opacity(0.62), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

/// The Script tab (2026-10-06): the script as a page of its own, for writing
/// it with Takes. The chat docks beside it, as on the other full-window tabs. Record shows the
/// same text as the prompter.
struct ScriptPage: View {
    var doc: SessionDoc

    var body: some View {
        // The whole width, one page: a column of 860 left dark strips beside it (2026-10-12).
        ScriptPane(doc: doc, onRecord: { SessionMode.set(.record) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScriptPane: View {
    @Environment(AppModel.self) var app
    @Environment(\.colorScheme) private var scheme
    var doc: SessionDoc
    /// On the Script tab, the bar gets a button that opens Record.
    var onRecord: (() -> Void)? = nil
    @State private var showHistory = false
    @StateObject private var comments = CommentStore()
    @State private var selection = ""
    @State private var draft: ReviewPlayer.Draft?
    @State private var focused: String?
    @State private var reveal: (quote: String, token: Int)?

    /// The file of the script on screen, as comments name it.
    private var scriptFile: String { doc.activeDraft == "main" ? "script.md" : "variants/\(doc.activeDraft).md" }
    private var scriptComments: [Comment] { comments.on(scriptFile) }

    /// On Record, the notch takes over: one prompter at a time. The Script tab keeps the text
    /// to edit, but it does not scroll.
    private var inNotch: Bool { app.notchOpen && onRecord == nil }

    var body: some View {
        let _ = Perf.body("ScriptPane")
        VStack(spacing: 0) {
            // Named sections (2026-11-11, board "script"), here and in Record's script column.
            BoardSections(board: "script", available: Self.sectionIDs(shot: app.shot != nil, notch: inNotch, recording: app.isRecording), region: "pane",
                          snapshots: { sectionSnapshots }) { section($0) }
        }
        .background(Theme.paper)
        // Daylight while you prepare; the prompter goes dark from the countdown on.
        .environment(\.colorScheme, app.lightsDown ? .dark : scheme)
        .animation(.easeInOut(duration: 0.45), value: app.lightsDown)
        .sheet(isPresented: $showHistory) { HistorySheet(doc: doc) }
        .onAppear { comments.load(doc.url) }
        .onChange(of: doc.url) { comments.load(doc.url); draft = nil; focused = nil }
        .onChange(of: doc.activeDraft) { draft = nil; focused = nil }
        .onFilesChanged(in: doc.url) { if !app.isRecording { comments.load(doc.url) } }
    }

    /// The sections on screen, in Takes's order (2026-11-11).
    nonisolated static func sectionIDs(shot: Bool, notch: Bool, recording: Bool) -> [String] {
        var ids = shot ? ["script.shot"] : ["script.drafts", "script.hooks"]
        if notch { return ids + ["script.notch"] }
        if !recording { ids.append("script.comments") }
        return ids + ["script.editor", "script.controls"]
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "script.shot": if let shot = app.shot { ShotBanner(shot: shot) }
        case "script.drafts": DraftBar(doc: doc, showHistory: $showHistory)
        case "script.hooks": HookPicker(doc: doc)
        case "script.notch": NotchStandIn()
        case "script.comments":
            ScriptCommentList(comments: scriptComments, focused: focused) { c in
                withAnimation(Theme.motion) { draft = nil; focused = c.id }
                if let q = c.quote { reveal = (q, (reveal?.token ?? 0) + 1) }
            }
        case "script.editor": editor
        case "script.controls": ScriptControls(onRecord: onRecord)
        default: EmptyView()
        }
    }

    /// What a mod reads as data.section, built only when a mod asks for a Script section.
    private var sectionSnapshots: [String: [String: Any]] {
        let place = onRecord == nil ? "record" : "script"
        let text = doc.activeText
        let drafts: [[String: Any]] = [["slug": "main", "name": "Main", "author": "", "note": "The main script"]] + doc.variants.map {
            ["slug": $0.slug, "name": $0.name, "author": $0.author, "note": $0.note]
        }
        let open = scriptComments.filter(\.open).count
        return [
            "script.shot": ["shot": app.shot.map { ["id": $0.id, "kind": $0.kind, "say": $0.say, "do": $0.how] as [String: Any] } ?? NSNull(), "place": place],
            "script.drafts": ["drafts": drafts.map { d in d.merging(["on": doc.activeDraft == d["slug"] as? String,
                                                                    "favorite": doc.meta.favorite == d["slug"] as? String]) { $1 } },
                              "active": doc.activeDraft, "history": doc.historyCount, "recording": app.isRecording, "place": place],
            "script.hooks": ["file": HookStore.file(doc.url).path, "recording": app.isRecording, "place": place],
            "script.notch": ["recording": app.isRecording, "scrolling": app.scrolling, "following": app.following],
            "script.comments": ["comments": scriptComments.prefix(50).map { c -> [String: Any] in
                ["id": c.id, "text": c.text, "quote": c.quote ?? NSNull(), "open": c.open, "reply": c.replies?.last?.text ?? NSNull()]
            }, "count": scriptComments.count, "open": open, "file": scriptFile, "place": place],
            "script.editor": ["file": scriptFile, "text": String(text.prefix(4000)), "length": text.count, "empty": text.isEmpty,
                              "draft": doc.activeDraft, "place": place],
            "script.controls": ["scrolling": app.scrolling, "following": app.following, "speed": app.speed, "font_size": app.fontSize,
                                "follow_voice": app.followVoice, "auto_scroll": app.autoScroll, "countdown": app.countdownOn,
                                "record_button": onRecord != nil, "place": place],
        ]
    }

    private var editor: some View {
            ZStack(alignment: .topLeading) {
                // A storyboard shot shows only its own lines.
                Prompter(text: app.shot.map { s in .constant(s.say) } ?? Binding(get: { doc.activeText }, set: { doc.activeText = $0 }),
                         contentKey: app.shot.map { "\(doc.url.path)#shot-\($0.id)" } ?? "\(doc.url.path)#\(doc.activeDraft)",
                         fontSize: app.fontSize, scrolling: app.scrolling && !app.notchOpen,
                         speed: app.speed, editable: !app.isRecording, resetToken: app.resetToken,
                         dark: app.lightsDown,
                         highlights: app.isRecording ? [] : scriptComments.filter(\.open).compactMap(\.quote),
                         reveal: reveal,
                         onSelect: { selection = $0 },
                         onComment: startComment,
                         voice: app.following && !app.notchOpen ? app.voice : nil,
                         claimFocus: {
                             guard app.focusHomeScript == doc.url else { return false }
                             app.focusHomeScript = nil
                             return true
                         })
                if doc.activeText.isEmpty {
                    // In the script's own font, size and place, so the cursor sits just before it.
                    // The text view starts at its inset (40, 36) plus 5 pt of line padding on each side.
                    Text("Paste your script here…")
                        .font(Font(Theme.prompter(app.fontSize))).lineSpacing(app.fontSize * 0.35)
                        .foregroundStyle(Theme.faint)
                        .padding(.horizontal, 45).padding(.top, 36)
                        .allowsHitTesting(false)
                }
                // Reading line: keep your eyes here.
                GeometryReader { g in
                    Capsule().fill(Theme.accent.opacity(app.isRecording ? 0.9 : 0.5))
                        .frame(width: 4, height: app.fontSize * 1.3)
                        .offset(x: 14, y: g.size.height * 0.28)
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                if !selection.isEmpty && draft == nil && !app.isRecording && !app.scrolling {
                    Button(action: startComment) {
                        StagePill(text: "Comment", icon: "text.bubble", accent: true)
                    }
                    .buttonStyle(.plain)
                    .help("Comment on the selected text, for Takes")
                    .padding(12)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomLeading) { commentCard.padding(12) }
            .animation(Theme.motion, value: selection.isEmpty)
    }

}

private struct ScriptControls: View {
    @Environment(AppModel.self) private var app
    let onRecord: (() -> Void)?

    var body: some View {
            // The line over the bar is the board's (BoardChromeTable, 2026-11-15).
            // The full bar when it fits; half a screen wide, the two options go in a menu
            // (2026-10-02: the bar overflowed beside the chat, under a floating camera pill).
            ViewThatFits(in: .horizontal) {
                controls(compact: false)
                controls(compact: true)
            }
            .controlSize(.small)
            .font(Theme.sans(12, .medium))
            .tint(Theme.accent)
            .padding(.leading, 12).padding(.vertical, 8)
            // The round chat button sits over the bar's right end, except beside the chat.
            .padding(.trailing, 64)
            .background(Theme.paper)
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: 8) {
            if let onRecord {
                Button(action: onRecord) {
                    Label("Record", systemImage: "record.circle").labelStyle(.titleAndIcon).padding(.horizontal, 6).frame(height: 28)
                }
                .buttonStyle(PillGhostStyle())
                .help("Open Record: the camera, this script as the prompter, and the takes (⌘1)")
            }
            Button { app.scrolling.toggle() } label: {
                Image(systemName: app.scrolling ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, height: 30)
                    .background(Theme.accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(app.following ? "Listen and follow your voice / stop (Space when not typing, ⌘P)"
                                : "Play / pause (Space when not typing, ⌘P)")
            Button { app.resetToken += 1 } label: {
                Image(systemName: "arrow.up.to.line").frame(width: 28, height: 28)
            }
            .buttonStyle(PillGhostStyle())
            .help("Back to top")
            HStack(spacing: 7) {
                Image(systemName: "tortoise").foregroundStyle(Theme.faint)
                Slider(value: Binding(get: { app.speed }, set: { app.speed = $0 }), in: 5...200)
                    .frame(width: compact ? 64 : 100)
                Image(systemName: "hare").foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(Theme.hover, in: Capsule())
            .opacity(app.following ? 0.45 : 1)
            .help(app.following ? "Scroll speed, when the prompter does not follow your voice" : "Scroll speed")
            if !compact {
                ToggleChip(title: "Voice", icon: "waveform", on: Binding(get: { app.followVoice }, set: { app.followVoice = $0 }))
                    .help(app.followVoice ? "Follows your voice: the text moves as you talk. Off: it scrolls at the set speed."
                                          : "Follow your voice: the text moves as you talk")
            }
            Spacer(minLength: 6)
            PrompterPlaces()
            HStack(spacing: 0) {
                Button { app.fontSize = max(14, app.fontSize - 4) } label: {
                    Text("A").font(Theme.sans(11, .semibold)).frame(width: 26, height: 28)
                }
                .help("Smaller text")
                Rectangle().fill(Theme.border).frame(width: 1, height: 14)
                Button { app.fontSize = min(96, app.fontSize + 4) } label: {
                    Text("A").font(Theme.sans(15, .semibold)).frame(width: 26, height: 28)
                }
                .help("Larger text")
            }
            .buttonStyle(PillGhostStyle())
            .background(Theme.hover, in: Capsule())
            if compact {
                let app = app
                TakesMenuButton(help: "Voice follow, auto-scroll and countdown") {
                    Image(systemName: "slider.horizontal.3")
                } content: {
                    // Checks that switch in place, as the toggles did.
                    MenuButton("Follow my voice", icon: "waveform", checked: app.followVoice, keepsOpen: true) { app.followVoice.toggle() }
                    MenuButton("Auto-scroll when recording starts", icon: "arrow.down", checked: app.autoScroll, keepsOpen: true) {
                        app.autoScroll.toggle()
                    }
                    MenuButton("3s countdown", icon: "timer", checked: app.countdownOn, keepsOpen: true) { app.countdownOn.toggle() }
                }
                .fixedSize()
            } else {
                ToggleChip(title: "Auto-scroll", icon: "arrow.down", on: Binding(get: { app.autoScroll }, set: { app.autoScroll = $0 }))
                    .help("Start scrolling when recording starts")
                ToggleChip(title: "Countdown", icon: "timer", on: Binding(get: { app.countdownOn }, set: { app.countdownOn = $0 }))
                    .help("Count down 3, 2, 1 before the take starts")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

}

extension ScriptPane {
    private func startComment() {
        guard !selection.isEmpty, !app.isRecording else { return }
        withAnimation(Theme.motion) { focused = nil; draft = ReviewPlayer.Draft(quote: selection, timed: false) }
    }

    @ViewBuilder private var commentCard: some View {
        if let d = draft {
            Composer(draft: Composer.bind($draft, d),
                     onSend: {
                         let text = (draft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                         guard !text.isEmpty, let q = draft?.quote else { return }
                         if let c = comments.add(script: scriptFile, quote: q, text: text) {
                             app.show(toast: "Comment \(c.id) saved for Takes")
                         }
                         withAnimation(Theme.motion) { draft = nil }
                     },
                     onCancel: { withAnimation(Theme.motion) { draft = nil } },
                     onArea: {})
        } else if let id = focused, let i = scriptComments.firstIndex(where: { $0.id == id }) {
            let c = scriptComments[i]
            CommentCard(comment: c, number: i + 1,
                        onEdit: { comments.setText(id, $0) },
                        onResolve: { comments.setResolved(id, c.open) },
                        onDelete: { comments.delete(id); focused = nil },
                        onClose: { withAnimation(Theme.motion) { focused = nil } },
                        onJump: { app.jump(to: doc.url.appending(path: $0), at: $1) })
        }
    }
}

/// Two more places for the script (2026-10-07): the notch, under the camera, and a window of its
/// own that can be mirrored.
/// Record while the script is in the notch (2026-10-07): the notch is the prompter, so this
/// column is a simple recorder, with no second copy of the script scrolling along.
struct NotchStandIn: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 12)
            // A small picture of the notch with lines of text under it.
            ZStack(alignment: .top) {
                NotchShape().fill(.black)
                VStack(spacing: 5) {
                    ForEach([0.8, 0.95, 0.6], id: \.self) { w in
                        Capsule().fill(.white.opacity(0.75)).frame(width: 150 * w, height: 4)
                    }
                }
                .padding(.top, 26)
            }
            .frame(width: 180, height: 62)
            VStack(spacing: 6) {
                Text("Your script is in the notch").font(Theme.sans(18, .semibold)).foregroundStyle(Theme.ink)
                Text("Read it right under your camera. Press play and talk, and it follows your voice.")
                    .font(Theme.sans(13)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center).frame(maxWidth: 300)
            }
            Button { app.toggleRecord() } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: app.isRecording ? 2 : 6).fill(.white)
                        .frame(width: app.isRecording ? 10 : 12, height: app.isRecording ? 10 : 12)
                    Text(app.isRecording ? "Stop the take" : "Record a take")
                }
                .font(Theme.sans(14, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 22).frame(height: 40)
                .background(Theme.danger, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Start or stop a take: camera and mic")
            HStack(spacing: 8) {
                Button { app.scrolling.toggle() } label: {
                    Label(app.scrolling ? (app.following ? "Stop listening" : "Pause") : (app.following ? "Listen" : "Scroll"),
                          systemImage: app.scrolling ? "pause.fill" : "play.fill")
                        .padding(.horizontal, 8).frame(height: 28)
                }
                .buttonStyle(PillGhostStyle())
                .background(Theme.hover, in: Capsule())
                .help("Start or stop the script in the notch")
                ToggleChip(title: "Voice", icon: "waveform", on: Binding(get: { app.followVoice }, set: { app.followVoice = $0 }))
                    .help("On: the text follows your voice. Off: it scrolls at a set speed.")
                Button { app.resetToken += 1 } label: {
                    Image(systemName: "arrow.up.to.line").frame(width: 28, height: 28)
                }
                .buttonStyle(PillGhostStyle())
                .background(Theme.hover, in: Capsule())
                .help("Back to the top")
            }
            .font(Theme.sans(12, .medium))
            Spacer(minLength: 12)
            Button("Show the script here instead") { NotchPanel.shared.close() }
                .buttonStyle(.plain).font(Theme.sans(12)).foregroundStyle(Theme.accent)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .background(Theme.paper)
    }
}

/// The menu item for the prompter window: a view, to get `openWindow`.
struct PrompterWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View { Button("Script in Its Own Window") { openWindow(id: "prompter") } }
}

struct PrompterPlaces: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            Button { NotchPanel.shared.toggle(app) } label: {
                Image(systemName: "rectangle.topthird.inset.filled").frame(width: 28, height: 28)
            }
            .help("Script in the notch, under the camera (⌥⌘N)")
            Rectangle().fill(Theme.border).frame(width: 1, height: 14)
            Button { openWindow(id: "prompter") } label: {
                Image(systemName: "macwindow.on.rectangle").frame(width: 28, height: 28)
            }
            .help("Script in a window of its own: any display, full screen, mirrored for a glass rig")
        }
        .buttonStyle(PillGhostStyle())
        .background(Theme.hover, in: Capsule())
    }
}

/// An option you switch on and off with one click: a soft blue chip with a check when on.
struct ToggleChip: View {
    let title: String
    let icon: String
    @Binding var on: Bool
    @State private var hover = false

    var body: some View {
        Button { withAnimation(Theme.motion) { on.toggle() } } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark" : icon).font(.system(size: 10, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                Text(title).font(Theme.sans(12, .medium)).lineLimit(1)
            }
            .foregroundStyle(on ? Theme.accentInk : hover ? Theme.ink : Theme.muted)
            .padding(.horizontal, 10).frame(height: 28)
            .background(Capsule().fill(on ? Theme.accentSoft : hover ? Theme.hover : .clear))
            .overlay(Capsule().strokeBorder(on ? .clear : Theme.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Theme.motion, value: hover)
    }
}

/// Script comments above the teleprompter, like the hook list. Click one to show it in the text.
struct ScriptCommentList: View {
    let comments: [Comment]
    let focused: String?
    let pick: (Comment) -> Void
    @AppStorage("scriptCommentsCollapsed") private var collapsed = false

    var body: some View {
        // Only while a comment waits for Claude: all resolved, the bar is noise (2026-10-02).
        if comments.contains(where: \.open) {
            let open = comments.filter(\.open).count
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(Theme.motion) { collapsed.toggle() } } label: {
                    HStack(spacing: 8) {
                        Text("COMMENTS").font(Theme.mono(10.5, .medium)).foregroundStyle(Theme.accent)
                        Text(open > 0 ? "\(open) open for Takes" : "all resolved")
                            .font(Theme.mono(10.5)).foregroundStyle(Theme.muted)
                        Spacer()
                        Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !collapsed {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(comments.enumerated()), id: \.element.id) { i, c in
                                row(i + 1, c)
                            }
                        }
                        .padding(.horizontal, 10).padding(.bottom, 8)
                    }
                    .frame(maxHeight: 150)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .background(Theme.canvas)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        }
    }

    private func row(_ n: Int, _ c: Comment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(Theme.mono(10, .bold)).foregroundStyle(.white)
                .frame(minWidth: 16, minHeight: 16)
                .background(c.open ? Theme.accent : Theme.faint, in: RoundedRectangle(cornerRadius: 3))
            Text(c.text).font(Theme.sans(12.5)).foregroundStyle(c.open ? Theme.ink : Theme.faint)
                .lineLimit(1)
            if let r = c.replies?.last, r.by != "user" {
                Text("↳ \(r.text)").font(Theme.sans(11.5)).foregroundStyle(Theme.accentInk).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(focused == c.id ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { pick(c) }
        .help(c.quote.map { "“\($0)”" } ?? c.text)
    }
}

/// Tabs for the main script and its variants, plus the history button, on the prompter's page.
struct DraftBar: View {
    @Environment(AppModel.self) var app
    var doc: SessionDoc
    @Binding var showHistory: Bool
    @State private var renaming: String?
    @State private var draftName = ""
    @FocusState private var renameFocused: Bool

    var body: some View {
        let _ = Perf.body("DraftBar")
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        chip("main", "Main", author: "", note: "The main script")
                        ForEach(doc.variants) { v in chip(v.slug, v.name, author: v.author, note: v.note) }
                        Button {
                            doc.newVariant(name: "Variant \(doc.variants.count + 1)", text: doc.activeText)
                        } label: { Image(systemName: "plus").padding(5).foregroundStyle(Theme.muted) }
                        .buttonStyle(.borderless)
                        .help("New variant (copy of what you see)")
                    }
                    .padding(.vertical, 9)
                }
                Button { showHistory = true } label: {
                    Label("\(doc.historyCount)", systemImage: "clock.arrow.circlepath")
                        .font(Theme.mono(11, .medium)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.borderless)
                .help("Script history")
            }
            .padding(.horizontal, 14)
            if doc.activeDraft != "main", let v = doc.variants.first(where: { $0.slug == doc.activeDraft }) {
                HStack(spacing: 8) {
                    Image(systemName: v.author == "claude" ? "sparkles" : "person.fill")
                    Text(v.note.isEmpty ? "Variant\(v.author.isEmpty ? "" : " by \(v.author.capitalized)")" : v.note)
                        .lineLimit(1)
                    Spacer()
                    Button("Use as Main") { doc.promote(v.slug) }
                        .help("This variant becomes the main script. The old main stays in history.")
                }
                .font(Theme.sans(11.5))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .background(Theme.paper)
        .disabled(app.isRecording)
    }

    @ViewBuilder
    private func chip(_ slug: String, _ name: String, author: String, note: String) -> some View {
        let on = doc.activeDraft == slug
        let favorite = doc.meta.favorite == slug
        Group {
            if renaming == slug {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .frame(width: max(80, CGFloat(draftName.count) * 8))
                    .onSubmit { commitRename() }
                    .onExitCommand { renaming = nil }
                    .onChange(of: renameFocused) { _, f in if !f { commitRename() } }
            } else {
                HStack(spacing: 4) {
                    if favorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.accent) }
                    if author == "claude" { Image(systemName: "sparkles").font(.caption2) }
                    Text(name).lineLimit(1)
                }
            }
        }
        .font(Theme.sans(12.5, on ? .semibold : .medium))
        .foregroundStyle(on ? Theme.accentInk : Theme.muted)
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(on ? Theme.accentSoft : Theme.hover, in: Capsule())
        .contentShape(Rectangle())
        // Switch on mouse-down of the first click. A plain onTapGesture next to a double-tap waits
        // out the double-click interval before it fires, which made switching feel slow.
        .gesture(TapGesture(count: 2).onEnded { startRename(slug, name) })
        .simultaneousGesture(TapGesture().onEnded { if renaming != slug && doc.activeDraft != slug { doc.activeDraft = slug } })
        .help(slug == "main" ? "Main script" : "\(note.isEmpty ? name : note) · double-click to rename")
        .takesContextMenu { [doc] in
            MenuButton(favorite ? "Remove favorite" : "Mark as favorite", icon: favorite ? "star.slash" : "star") {
                doc.toggleFavorite(slug)
            }
            if slug != "main" {
                MenuButton("Rename…", icon: "pencil") { startRename(slug, name) }
                MenuButton("Use as main script", icon: "arrow.up.doc") { doc.promote(slug) }
                MenuDivider()
                MenuButton("Delete variant", icon: "trash", danger: true) { doc.deleteVariant(slug) }
            }
        }
    }

    private func startRename(_ slug: String, _ name: String) {
        guard slug != "main" else { return }
        draftName = name
        renaming = slug
        DispatchQueue.main.async { renameFocused = true }
    }

    private func commitRename() {
        guard let slug = renaming else { return }
        FieldUndo.drop()
        renaming = nil
        doc.renameVariant(slug, to: draftName)
    }
}

struct HistorySheet: View {
    var doc: SessionDoc

    var body: some View {
        VersionsSheet(title: "Script history", subtitle: doc.meta.title,
                      empty: "Takes saves a version while you edit, before each take, and whenever the chat changes the script.",
                      load: { doc.snapshotDirty(); return doc.versions() },
                      draftName: doc.draftName, restore: doc.restore)
    }
}

/// Saved versions on the left, the picked one on the right, and Restore. For the script and the post.
struct VersionsSheet: View {
    let title: String
    let subtitle: String
    let empty: String
    let load: () -> [ScriptVersion]
    let draftName: (String) -> String
    let restore: (ScriptVersion) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [ScriptVersion] = []
    @State private var selected: ScriptVersion.ID?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(Theme.sans(17, .bold))
                Text(subtitle).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(AccentButtonStyle(kind: .quiet))
            }
            .padding(14)
            Rule()
            if versions.isEmpty {
                ContentUnavailableView("No versions yet", systemImage: "clock", description: Text(empty))
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(versions) { v in
                                SideRow(selected: selected == v.id) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 5) {
                                            Image(systemName: v.author == "claude" ? "sparkles" : "person.fill")
                                                .font(.caption).foregroundStyle(Theme.accent)
                                            Text(v.note.isEmpty ? "Saved" : v.note)
                                                .font(Theme.sans(13, selected == v.id ? .bold : .medium)).lineLimit(1)
                                        }
                                        Text("\(SessionList.when(v.created)) · \(draftName(v.draft))")
                                            .font(Theme.mono(10.5)).foregroundStyle(Theme.muted)
                                    }
                                }
                                .onTapGesture { selected = v.id }
                            }
                        }
                        .padding(8)
                    }
                    .background(Theme.surface)
                    .frame(width: 280)
                    Rule(vertical: true)
                    ScrollView {
                        Text(versions.first { $0.id == selected }?.text() ?? "")
                            .font(Theme.sans(15))
                            .lineSpacing(5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                    }
                }
                Rule()
                HStack {
                    Text("Restoring saves the current text as a version first, so nothing is lost.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Restore This Version") {
                        if let v = versions.first(where: { $0.id == selected }) { restore(v); dismiss() }
                    }
                    .buttonStyle(AccentButtonStyle(kind: .solid))
                    .disabled(selected == nil)
                }
                .padding(14)
            }
        }
        .frame(width: 860, height: 560)
        .presentationBackground(Theme.paper)
        .tint(Theme.accent)
        .font(Theme.body)
        .onAppear {
            versions = load()
            selected = versions.first?.id
        }
    }
}

// MARK: - AppKit bridges

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    var fill = false
    var rotation: CGFloat = 0
    /// Rounds the layer itself: SwiftUI's clip does not reach the preview layer.
    var corner: CGFloat = 0
    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ nsView: PreviewView, context: Context) {
        nsView.fill = fill; nsView.rotation = rotation
        if nsView.layer?.cornerRadius != corner { nsView.layer?.cornerRadius = corner; nsView.layer?.cornerCurve = .continuous }
    }
}

struct PlayerView: NSViewRepresentable {
    let url: URL
    var onPlayer: (AVPlayer) -> Void = { _ in }
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        v.showsFrameSteppingButtons = true
        let player = AVPlayer(url: url)
        v.player = player
        onPlayer(player)
        player.play()
        return v
    }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) { nsView.player?.pause() }
}

final class PreviewView: NSView {
    private let preview: AVCaptureVideoPreviewLayer
    var fill = false { didSet { preview.videoGravity = fill ? .resizeAspectFill : .resizeAspect } }
    /// Turns an upright iPhone's frames upright, as the take will be.
    var rotation: CGFloat = 0 { didSet { if rotation != oldValue { turn() } } }

    /// On the camera queue: the connection takes the session's lock (see deinit).
    private func turn() {
        let p = preview, angle = rotation
        CameraRecorder.queue.async {
            guard let c = p.connection, c.isVideoRotationAngleSupported(angle), c.videoRotationAngle != angle else { return }
            c.videoRotationAngle = angle
        }
    }

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.stageNS.cgColor
        preview.videoGravity = .resizeAspect
        preview.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))  // mirror, like a mirror
        layer?.addSublayer(preview)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The layer lets go of the session on the camera queue, never on the main thread. A layer freed
    /// on the main thread takes the session's lock; a stopRunning() on the camera queue holds that
    /// lock and waits for the main thread. The app froze when both met (a file opened over the camera).
    deinit {
        let p = preview
        CameraRecorder.queue.async { p.session = nil }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.bounds = bounds
        preview.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        turn()
    }
}

/// Teleprompter: an NSTextView that doubles as the script editor and scrolls itself.
struct Prompter: NSViewRepresentable {
    @Binding var text: String
    var contentKey: String
    var fontSize: Double
    var scrolling: Bool
    var speed: Double
    var editable: Bool
    var resetToken: Int
    /// Navy page and white type from the countdown on; the app's paper and ink before.
    var dark = false
    /// Quotes of open script comments, highlighted in the text.
    var highlights: [String] = []
    /// Bump with a quote to select and show it.
    var reveal: (quote: String, token: Int)? = nil
    var onSelect: (String) -> Void = { _ in }
    var onComment: () -> Void = {}
    /// Voice follow: keeps the next word to say on the reading line and dims the words said.
    /// Nil: the text scrolls at `speed`.
    var voice: VoiceFollow? = nil
    /// Where the line to read sits, as a share of the height (the red mark on Record).
    var readingLine: CGFloat = 0.28
    var inset = NSSize(width: 40, height: 36)
    /// The page from the countdown on. Nil: the stage's navy. The notch is black.
    var darkPage: NSColor? = nil
    /// Another typeface than `Theme.prompter` (the notch: mono or Inter).
    var font: NSFont? = nil
    /// Lines in the middle (the notch, 2026-10-29).
    var centered = false
    /// With voice follow: lines read go dim, the words said on this line go bright, and the
    /// rest waits a little dim (the notch, 2026-10-29). Off: only the words said go dim.
    var focusLine = false
    var claimFocus: (() -> Bool)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.drawsBackground = true
        tv.insertionPointColor = NSColor(Theme.accent)
        tv.textContainerInset = inset
        scroll.drawsBackground = true
        scroll.scrollerStyle = .overlay
        tv.string = text
        // The cursor starts at the top: left at the end, the view scrolls down to keep it in sight.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        context.coordinator.scroll = scroll
        context.coordinator.watchSize()
        apply(to: tv, context: context)
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.setScrolling(false, speed: 0)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        let c = context.coordinator
        c.parent = self
        if claimFocus?() == true {
            // Continue typing at the end of the text that created the session, not before it.
            DispatchQueue.main.async { [weak tv] in
                guard let tv, let window = tv.window else { return }
                window.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
            }
        }
        if c.lastKey != contentKey {
            // Switched session or variant: always replace, even while the text view has focus.
            c.lastKey = contentKey
            tv.string = text
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            c.fontApplied = 0
            c.scrollToTop()
            // Another script: voice follow starts at its first word.
            if let v = voice { DispatchQueue.main.async { v.jump(to: 0) } }
        } else if tv.string != text && !c.isEditing {
            // A first script, written by the chat, starts at its first line, not at its end.
            let first = tv.string.isEmpty
            tv.string = text
            c.fontApplied = 0
            if first { tv.setSelectedRange(NSRange(location: 0, length: 0)); c.scrollToTop() }
        }
        apply(to: tv, context: context)
    }

    private func apply(to tv: NSTextView, context: Context) {
        let font = self.font ?? Theme.prompter(fontSize)
        let ink = dark ? NSColor.white : Theme.inkNS
        let style = "\(font.fontName)|\(centered)|\(focusLine)"
        if context.coordinator.darkApplied != dark {
            context.coordinator.darkApplied = dark
            context.coordinator.fontApplied = 0
            let page = dark ? darkPage ?? Theme.stageNS : Theme.paperNS
            tv.backgroundColor = page
            tv.enclosingScrollView?.backgroundColor = page
            // A clear page draws nothing. Filled, clear copies over what is under it: the notch's
            // black went see-through under the text, and the menu bar showed (2026-10-30).
            let draws = page.alphaComponent > 0
            tv.drawsBackground = draws
            tv.enclosingScrollView?.drawsBackground = draws
            tv.selectedTextAttributes = [.backgroundColor: NSColor(Theme.accent).withAlphaComponent(dark ? 0.45 : 0.22)]
        }
        if context.coordinator.fontApplied != fontSize || context.coordinator.styleApplied != style {
            context.coordinator.fontApplied = fontSize
            context.coordinator.styleApplied = style
            context.coordinator.dimmed = nil
            tv.font = font
            let para = NSMutableParagraphStyle()
            para.lineSpacing = fontSize * 0.35
            para.alignment = centered ? .center : .natural
            tv.defaultParagraphStyle = para
            tv.textStorage?.addAttributes([.font: font, .paragraphStyle: para, .foregroundColor: ink],
                                          range: NSRange(location: 0, length: tv.string.utf16.count))
            tv.typingAttributes = [.font: font, .paragraphStyle: para, .foregroundColor: ink]
        }
        tv.isEditable = editable
        let c = context.coordinator
        if c.lastReset != resetToken {
            c.lastReset = resetToken
            c.scrollToTop()
        }
        c.setScrolling(scrolling && voice == nil, speed: speed)
        c.follow(tv)
        c.highlight(tv, highlights)
        if let reveal, reveal.token != c.lastReveal {
            c.lastReveal = reveal.token
            let r = (tv.string as NSString).range(of: reveal.quote)
            if r.location != NSNotFound {
                tv.setSelectedRange(r)
                tv.scrollRangeToVisible(r)
                tv.showFindIndicator(for: r)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Prompter
        weak var scroll: NSScrollView?
        var lastReset: Int
        var lastKey: String
        var fontApplied: Double = 0
        var styleApplied = ""
        var darkApplied: Bool?
        var isEditing = false
        var lastReveal = 0
        private var lit: (String, [String])?
        private var timer: Timer?
        private var speed: Double = 40
        private var offset: CGFloat = 0

        private var stopObserver: NSObjectProtocol?
        private var followObservers: [NSObjectProtocol] = []
        /// The script cut into words, for voice follow. Rebuilt when the text changes.
        private var words = ScriptFollower("")
        /// What is dimmed now: the text, the word count said and the width it wrapped at (the
        /// line in focus changes with it). Nil: draw it again.
        var dimmed: (String, Int, CGFloat)?

        init(_ p: Prompter) {
            parent = p; lastReset = p.resetToken; lastKey = p.contentKey
            super.init()
            stopObserver = NotificationCenter.default.addObserver(forName: .takesStopScrolling, object: nil, queue: .main) {
                [weak self] _ in self?.setScrolling(false, speed: self?.speed ?? 40)
            }
            followObservers.append(NotificationCenter.default.addObserver(forName: .takesFollowMoved, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.moved() }
            })
            followObservers.append(NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: .main) {
                [weak self] n in MainActor.assumeIsolated { self?.handScrolled(n.object as? NSScrollView) }
            })
        }

        deinit {
            timer?.invalidate()
            if let stopObserver { NotificationCenter.default.removeObserver(stopObserver) }
            followObservers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        // MARK: Voice follow

        private var textView: NSTextView? { scroll?.documentView as? NSTextView }

        /// A new size rewraps the text: put the line to read back on the reading line. Also the
        /// first layout, when the view had no height yet.
        func watchSize() {
            // The line in focus follows the wrap: at once, in the same layout pass, so a line
            // read never shows bright for a moment.
            if let tv = textView {
                tv.postsFrameChangedNotifications = true
                followObservers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: tv, queue: nil) {
                    [weak self] _ in MainActor.assumeIsolated {
                        guard let self, self.parent.focusLine, let tv = self.textView, let d = self.dimmed,
                              d.2 != tv.textContainer?.size.width ?? 0 else { return }
                        self.follow(tv)
                    }
                })
            }
            guard let clip = scroll?.contentView else { return }
            clip.postsFrameChangedNotifications = true
            followObservers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated {
                    // A session switch changes the frame several times in one turn: place once, after it.
                    guard let self, !self.placePending, self.parent.voice != nil else { return }
                    self.placePending = true
                    DispatchQueue.main.async {
                        self.placePending = false
                        guard let voice = self.parent.voice, let tv = self.textView else { return }
                        self.place(tv, word: voice.next, animated: false)
                        // The lines wrap again: the line in focus may hold other words now.
                        if self.parent.focusLine { self.dimmed = nil; self.follow(tv) }
                    }
                }
            })
        }
        private var placePending = false

        /// Dims the words said and brings the next one to the reading line, or clears the dimming
        /// when voice follow is off.
        @MainActor
        func follow(_ tv: NSTextView) {
            guard let lm = tv.layoutManager else { return }
            // Browsing sets a bookmark for Play, not words already spoken (2026-12-13).
            let voice = parent.editable && !parent.scrolling ? nil : parent.voice
            let said = voice?.next ?? 0
            let width = parent.focusLine ? tv.textContainer?.size.width ?? 0 : 0
            guard dimmed == nil || dimmed!.0 != tv.string || dimmed!.1 != said || dimmed!.2 != width else { return }
            // The first time, the view jumps to its place; after that it glides.
            let first = dimmed == nil
            dimmed = (tv.string, said, width)
            if voice != nil { DispatchQueue.main.async { self.place(tv, word: said, animated: !first) } }
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            guard voice != nil else { return }
            if words.text != tv.string { words = ScriptFollower(tv.string) }
            if parent.focusLine { return focus(tv, lm, said: said) }
            guard said > 0, said <= words.ranges.count else { return }
            let last = words.ranges[said - 1]
            let ink = (parent.dark ? NSColor.white : Theme.inkNS).withAlphaComponent(0.38)
            lm.addTemporaryAttributes([.foregroundColor: ink], forCharacterRange: NSRange(location: 0, length: last.location + last.length))
        }

        /// The line with the next word: lines above it at a third, the words said on it in full
        /// white, the rest at two thirds.
        @MainActor
        private func focus(_ tv: NSTextView, _ lm: NSLayoutManager, said: Int) {
            let ink = parent.dark ? NSColor.white : Theme.inkNS
            let length = (tv.string as NSString).length
            // Lines whose colour changes after a rewrap are not always drawn again by themselves.
            defer { tv.needsDisplay = true }
            lm.addTemporaryAttributes([.foregroundColor: ink.withAlphaComponent(0.62)], forCharacterRange: NSRange(location: 0, length: length))
            guard !words.ranges.isEmpty else { return }
            let nextWord = words.ranges[min(said, words.ranges.count - 1)]
            let at = said < words.ranges.count ? nextWord.location : length
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(length, at + 1)))
            var lineStart = at
            if at < length {
                var line = NSRange()
                _ = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: at), effectiveRange: &line)
                lineStart = lm.characterRange(forGlyphRange: line, actualGlyphRange: nil).location
            }
            if lineStart > 0 {
                lm.addTemporaryAttributes([.foregroundColor: ink.withAlphaComponent(0.32)], forCharacterRange: NSRange(location: 0, length: lineStart))
            }
            guard said > 0 else { return }
            let last = words.ranges[min(said, words.ranges.count) - 1]
            let end = last.location + last.length
            if end > lineStart {
                lm.addTemporaryAttributes([.foregroundColor: ink], forCharacterRange: NSRange(location: lineStart, length: end - lineStart))
            }
        }

        /// Voice follow found a new place: dim up to it and bring its line to the reading line.
        @MainActor
        private func moved() {
            guard parent.voice != nil, let tv = textView else { return }
            follow(tv)
        }

        @MainActor
        func place(_ tv: NSTextView, word: Int, animated: Bool) {
            guard let scroll, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            if words.text != tv.string { words = ScriptFollower(tv.string) }
            guard !words.ranges.isEmpty else { return }
            let r = words.ranges[min(word, words.ranges.count - 1)]
            // Only the text up to the word: laying out the whole script took most of a switch's
            // own time on long scripts (2026-10-11).
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: r.location + r.length))
            let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: tc)
            let clip = scroll.contentView
            // And a screen below it, so the page is tall enough to bring the word up to the line.
            lm.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: tc.size.width, height: rect.maxY + clip.bounds.height), in: tc)
            let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
            let y = min(maxY, max(0, rect.minY + tv.textContainerOrigin.y - clip.bounds.height * parent.readingLine))
            offset = y
            // The text has its real width by now: the line in focus may be another one.
            if parent.focusLine, let d = dimmed, d.2 != tc.size.width { follow(tv) }
            guard abs(clip.bounds.origin.y - y) > 1 else { return }
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.35
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
                }
            } else {
                clip.scroll(to: NSPoint(x: 0, y: y))
            }
            scroll.reflectScrolledClipView(clip)
        }

        /// After a scroll by hand, voice follow goes on from the line on the reading line.
        @MainActor
        private func handScrolled(_ s: NSScrollView?) {
            guard let s, s === scroll, let voice = parent.voice, let tv = textView,
                  let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            let clip = s.contentView
            let p = NSPoint(x: 4, y: clip.bounds.minY + clip.bounds.height * parent.readingLine
                            + parent.fontSize * 0.6 - tv.textContainerOrigin.y)
            let glyph = lm.glyphIndex(for: p, in: tc)
            if words.text != tv.string { words = ScriptFollower(tv.string) }
            voice.jump(to: words.word(at: lm.characterIndexForGlyph(at: glyph)))
        }

        func textDidBeginEditing(_ notification: Notification) { isEditing = true }
        func textDidEndEditing(_ notification: Notification) { isEditing = false }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let r = tv.selectedRange()
            let text = r.length > 0 ? (tv.string as NSString).substring(with: r) : ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { self.parent.onSelect(trimmed) }
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard view.selectedRange().length > 0 else { return menu }
            let item = NSMenuItem(title: "Comment for Takes…", action: #selector(commentFromMenu), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        @objc private func commentFromMenu() { parent.onComment() }

        /// Marks the quoted text of open comments. Temporary attributes: never saved, never typed over.
        func highlight(_ tv: NSTextView, _ quotes: [String]) {
            guard lit == nil || lit!.0 != tv.string || lit!.1 != quotes, let lm = tv.layoutManager else { return }
            lit = (tv.string, quotes)
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: all)
            for q in quotes where !q.isEmpty {
                let r = (tv.string as NSString).range(of: q)
                guard r.location != NSNotFound else { continue }
                lm.addTemporaryAttributes([.backgroundColor: NSColor(Theme.accent).withAlphaComponent(0.22),
                                           .underlineStyle: NSUnderlineStyle.single.rawValue,
                                           .underlineColor: NSColor(Theme.accent)], forCharacterRange: r)
            }
        }

        func scrollToTop() {
            guard let scroll else { return }
            offset = 0
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        func setScrolling(_ on: Bool, speed: Double) {
            self.speed = speed
            if on, timer == nil {
                offset = scroll?.contentView.bounds.origin.y ?? 0
                let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            } else if !on {
                timer?.invalidate()
                timer = nil
            }
        }

        private func tick() {
            // A timer whose view left the window has no one to stop it: stop here.
            guard let scroll, scroll.window != nil, let doc = scroll.documentView else {
                setScrolling(false, speed: speed); return
            }
            let clip = scroll.contentView
            // Follow manual scrolling (trackpad) while playing.
            if abs(clip.bounds.origin.y - offset) > 2 { offset = clip.bounds.origin.y }
            let maxY = max(0, doc.frame.height - clip.bounds.height)
            offset = min(maxY, offset + CGFloat(speed / 60))
            clip.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(clip)
        }
    }
}

/// ⌘B: moves the page with the sidebar's edge while `open` animates. The page already has its
/// new width (`target`), so only this offset changes per frame and nothing lays out again.
private struct DrawerOffset: GeometryEffect {
    var open: CGFloat
    var target: CGFloat
    var width: CGFloat
    var animatableData: CGFloat {
        get { open }
        set { open = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: (open - target) * width, y: 0))
    }
}
