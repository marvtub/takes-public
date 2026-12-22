import AppKit
import AVFoundation
import SwiftUI

// The screen pill (2026-10-13, design A1 on the canvas). One small bar over every app: pick
// Screen + camera, Screen or Camera, open the script in the notch, pick the camera, see the mic,
// and record. While a take runs the same bar has the time, Start over and Stop. With the notch
// open, the notch has the time, so there is one timer on screen. A round camera bubble shows you.
//
// Both panels are Takes windows, so ScreenRecorder leaves them out of the screen file.
// 2026-10-14: the pill is the one way to record the screen (Record's "Screen" button opens it).
// The Takes window goes away while the pill is up, and comes back when you close it or a take
// ends, on the new take.

@MainActor
final class ScreenPill {
    static let shared = ScreenPill()

    private var panel: NSPanel?
    private var bubble: NSPanel?
    private var bubbleDragged = false
    private var followWindow: Task<Void, Never>?
    private weak var app: AppModel?
    /// The Takes windows the pill put away. They come back when it goes.
    private var hidden: [NSWindow] = []
    private var moves: [NSObjectProtocol] = []
    /// A take ran since the pill came up: back to idle then means it ended, not a cancelled count.
    private var took = false

    /// Clear room round the bar and the bubble, so their shadows fade out and are not cut off at
    /// the window's edge (2026-10-14: hard, edgy shadows).
    static let room: CGFloat = 32
    static let barHeight: CGFloat = 48
    static let size = NSSize(width: 564 + 2 * room, height: barHeight + 2 * room)
    static let bubbleSize: CGFloat = 170
    static var bubbleWindow: CGFloat { bubbleSize + 2 * room }
    // New keys with the room: the old places were for the smaller windows.
    static let originKey = "screenPillOrigin"
    static let bubbleKey = "screenPillBubbleOrigin"

    var shown: Bool { panel?.isVisible == true }
    /// The pill has the Takes window put away: Takes must not quit for that (AppDelegate).
    var holdsWindows: Bool { !hidden.isEmpty }
    /// The bubble keeps the camera on (AppModel.holdCamera).
    var bubbleShown: Bool { bubble?.isVisible == true }

    func toggle(_ app: AppModel) { shown ? hide() : show(app) }

    func show(_ app: AppModel) {
        self.app = app
        guard !app.captureFenced else { return }
        // Opening the pill means the screen: a camera-only mode becomes screen and camera.
        if !app.mode.hasScreen { app.mode = .cameraScreen }
        took = false
        bubbleDragged = false
        app.screen.refreshDisplays()
        app.screen.prepareSelection()
        let p = panel ?? make(movable: true)
        if panel == nil {
            let host = NSHostingView(rootView: ScreenPillView().environment(app))
            host.frame = NSRect(origin: .zero, size: Self.size)
            p.contentView = host
            p.setContentSize(Self.size)
            p.setFrameOrigin(Self.origin(Self.originKey) ?? Self.defaultOrigin())
            watch(p, key: Self.originKey)
            moves.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.shown else { return }
                    self.app?.screen.refreshDisplays()
                    self.followTarget()
                }
            })
            panel = p
        }
        p.orderFrontRegardless()
        app.screenPillOpen = true
        syncBubble()
        if hidden.isEmpty { putAway() }
        // Not under tests: listing windows asks for screen recording access.
        if !AppModel.testing { Task { await app.screen.refreshWindows() } }
    }

    /// Full-screen Takes windows the pill took out of full screen. They go back in on the way back.
    private var wasFull: [NSWindow] = []
    private var exits: [NSObjectProtocol] = []

    /// The Takes window goes away, so it is not in front of what you show. A full-screen window
    /// first leaves full screen: put away in full screen it left a black Space (2026-10-14).
    private func putAway() {
        hidden = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0 !== panel && $0 !== bubble }
        for w in hidden {
            guard w.styleMask.contains(.fullScreen) else { w.orderOut(nil); continue }
            wasFull.append(w)
            exits.append(NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let p = ScreenPill.shared
                    if p.hidden.contains(where: { $0 === w }) { w.orderOut(nil) }
                }
            })
            w.toggleFullScreen(nil)
        }
    }

    private func bringBack() {
        exits.forEach(NotificationCenter.default.removeObserver)
        exits = []
        for w in hidden {
            w.makeKeyAndOrderFront(nil)
            if wasFull.contains(where: { $0 === w }), !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        }
        hidden = []
        wasFull = []
        NSApp.activate()
    }

    /// The pill goes, and the Takes window comes back. Record is camera only again: the screen
    /// is recorded only from the pill.
    func hide() {
        guard let app, app.phase == .idle else { return }
        followWindow?.cancel()
        panel?.orderOut(nil)
        bubble?.orderOut(nil)
        app.screenPillOpen = false
        app.mode = .camera
        app.screen.prepareSelection()
        bringBack()
        app.holdCamera()
    }

    /// The bubble shows while the pill does, for a mode with the camera.
    func syncBubble() {
        guard let app, shown, app.mode.hasCamera else {
            followWindow?.cancel()
            bubble?.orderOut(nil)
            app?.holdCamera()
            return
        }
        let b = bubble ?? make(movable: true)
        if bubble == nil {
            let side = Self.bubbleWindow
            let host = NSHostingView(rootView: PillBubble(session: app.camera.session, rotation: app.camera.previewRotation).environment(app))
            host.frame = NSRect(x: 0, y: 0, width: side, height: side)
            b.contentView = host
            b.setContentSize(NSSize(width: side, height: side))
            b.setFrameOrigin(Self.origin(Self.bubbleKey) ?? Self.defaultBubbleOrigin())
            watch(b, key: Self.bubbleKey)
            // willMove is for a user drag. Programmatic placement also sends didMove.
            moves.append(NotificationCenter.default.addObserver(forName: NSWindow.willMoveNotification, object: b, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.bubbleDragged = true
                    self?.followWindow?.cancel()
                }
            })
            bubble = b
        }
        followTarget()
        b.orderFrontRegardless()
        Task {
            guard shown, app.mode.hasCamera, app.wifiCamera == nil else { return }
            await app.camera.resume()
        }
    }

    /// The bubble follows the capture, never the other way round. A drag wins until the pill reopens.
    func followTarget() {
        followWindow?.cancel()
        guard let app, shown, app.mode == .cameraScreen, !bubbleDragged else { return }
        if let display = app.screen.display {
            placeBubble(on: display.id)
        } else if let window = app.screen.window {
            // A single app window can cross monitors during the take. Use Quartz coordinates
            // on both sides, then place the panel using the matching AppKit screen.
            followWindow = Task { [weak self] in
                var previous: CGDirectDisplayID?
                while !Task.isCancelled {
                    if let area = CursorLog.bounds(of: window.id),
                       let id = Self.displayForWindow(area, screens: NSScreen.screens.compactMap(\.displayNumber).map { ($0, CGDisplayBounds($0)) }),
                       id != previous {
                        self?.placeBubble(on: id)
                        previous = id
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
    }

    static func displayForWindow(_ area: CGRect, screens: [(CGDirectDisplayID, CGRect)]) -> CGDirectDisplayID? {
        screens.compactMap { id, frame -> (CGDirectDisplayID, CGFloat)? in
            let overlap = frame.intersection(area)
            return overlap.isEmpty ? nil : (id, overlap.width * overlap.height)
        }.max { $0.1 < $1.1 }?.0
    }

    private func placeBubble(on id: CGDirectDisplayID) {
        guard let frame = NSScreen.screens.first(where: { $0.displayNumber == id })?.visibleFrame,
              let origin = Self.bubbleOrigin(in: frame, saved: Self.origin(Self.bubbleKey), dragged: bubbleDragged)
        else { return }
        bubble?.setFrameOrigin(origin)
    }

    static func bubbleOrigin(in frame: CGRect, saved: CGPoint?, dragged: Bool) -> CGPoint? {
        guard !dragged else { return nil }
        if let saved, frame.contains(CGRect(origin: saved, size: NSSize(width: bubbleWindow, height: bubbleWindow))
            .insetBy(dx: room, dy: room)) { return saved }
        return frame.origin
    }

    func record() { app?.toggleRecord() }

    /// The phase changed. A take that ended closes the pill, and the Takes window comes back on
    /// it. A cancelled count keeps the pill up.
    func phase(_ now: Phase) {
        if case .recording = now { took = true }
        guard now == .idle, took, shown else { return }
        took = false
        hide()
    }

    private func watch(_ p: NSPanel, key: String) {
        moves.append(NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { n in
            guard let w = n.object as? NSWindow else { return }
            UserDefaults.standard.set([w.frame.origin.x, w.frame.origin.y], forKey: key)
        })
    }

    /// A saved place, if it is still on a screen.
    static func origin(_ key: String) -> NSPoint? {
        guard let a = UserDefaults.standard.array(forKey: key) as? [Double], a.count == 2 else { return nil }
        let p = NSPoint(x: a[0], y: a[1])
        return NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(p) } ? p : nil
    }

    static func defaultOrigin() -> NSPoint {
        let f = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        return NSPoint(x: (f.midX - size.width / 2).rounded(), y: f.minY + 28 - room)
    }

    static func defaultBubbleOrigin() -> NSPoint {
        let f = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        return NSPoint(x: f.minX + 32 - room, y: f.minY + 32 - room)
    }

    private func make(movable: Bool) -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isMovableByWindowBackground = movable
        p.sharingType = .none
        p.isReleasedWhenClosed = false
        return p
    }
}

/// The colours of the pill: dark on any wallpaper, like the notch.
private enum Pill {
    static let fill = Color(red: 0.118, green: 0.118, blue: 0.125)
    static let line = Color.white.opacity(0.14)
    static let on = Color.white.opacity(0.16)
    static let ink = Color.white
    static let dim = Color.white.opacity(0.55)
    static let red = Color(red: 1, green: 0.27, blue: 0.23)
}

struct ScreenPillView: View {
    @Environment(AppModel.self) private var app
    var body: some View { ScreenPillBar(screen: app.screen) }
}

private struct ScreenPillBar: View {
    @Environment(AppModel.self) private var app
    @ObservedObject var screen: ScreenRecorder
    /// Note shortcuts in screen takes (KeyLog.swift). Off by default, remembered.
    @AppStorage(KeyLog.defaultsKey) private var keys = false
    /// Why ⌨ did not turn on, for a few seconds.
    @State private var keysNote: String?
    private var wifi = WiFiControls()

    var body: some View {
        HStack(spacing: 2) {
            switch app.phase {
            case .idle: if let keysNote { note(keysNote) } else { idle }
            case .warming, .countdown, .starting: counting
            case .recording(let since): recording(since)
            case .finishing:
                Text("Saving the take…").font(Theme.sans(12.5, .medium)).foregroundStyle(Pill.dim).padding(.horizontal, 14)
            }
        }
        .padding(.leading, 6).padding(.trailing, 5)
        .frame(height: ScreenPill.barHeight)
        .background {
            // A soft shadow that fits in the room round the bar, and a hairline inside the edge.
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Pill.fill)
                .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Pill.line, lineWidth: 0.5))
        }
        .frame(width: ScreenPill.size.width, height: ScreenPill.size.height)
        .animation(Theme.motion, value: app.phase)
        .onChange(of: screen.target) { ScreenPill.shared.followTarget() }
        .onChange(of: app.phase) { _, now in
            ScreenPill.shared.phase(now)
            if now == .idle, app.screenPillOpen, app.mode.hasScreen, app.error != nil, !AppModel.testing {
                screen.refreshDisplays()
                Task { await screen.refreshWindows() }
            }
        }
        .onChange(of: app.mode) { wifi.request = nil; ScreenPill.shared.syncBubble() }
        .onChange(of: app.wifiCamera == nil) { ScreenPill.shared.syncBubble() }
        .onChange(of: app.screenPillOpen) { _, open in if !open { wifi.request = nil } }
        .onChange(of: app.captureFenced) { _, busy in if busy { wifi.request = nil } }
    }

    @ViewBuilder private var idle: some View {
        ForEach([Mode.cameraScreen, .screen, .camera]) { m in
            round(icon(m), help: m == .cameraScreen ? "Screen and camera" : m == .screen ? "Screen only" : "Camera only",
                  on: app.mode == m) { if !app.captureFenced { app.mode = m } }
        }
        divider
        round("text.alignleft", help: "Script in the notch (⌥⌘N)", on: app.notchOpen, accent: true) {
            NotchPanel.shared.toggle(app)
        }
        cameraMenu
        mic
        PillScreenMenu(screen: app.screen, on: app.mode.hasScreen)
        round("keyboard", help: keys ? "Shortcuts: noted in screen takes (typing only as when, never the keys)" : "Shortcuts: note ⌘ keys and special keys in screen takes, and when you type (for the zoom)",
              on: keys && app.mode.hasScreen) { toggleKeys() }
            .opacity(app.mode.hasScreen ? 1 : 0.4)
            .disabled(!app.mode.hasScreen)
        recordButton
        Button { ScreenPill.shared.hide() } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Pill.dim)
                .frame(width: 22, height: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Close the pill: back to Takes (⌥⌘R)")
    }

    /// The first turn-on asks for Input Monitoring once. Not allowed: it stays off and says why.
    private func toggleKeys() {
        if keys { keys = false; return }
        if KeyLog.ask() { keys = true; return }
        keysNote = "Shortcuts need Input Monitoring for Takes"
        Task { try? await Task.sleep(for: .seconds(6)); keysNote = nil }
    }

    private func note(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pill.dim)
            Text(text).font(Theme.sans(12.5, .medium)).foregroundStyle(Pill.ink).lineLimit(1)
            Button("Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                keysNote = nil
            }
            .buttonStyle(.plain).font(Theme.sans(12.5, .semibold)).foregroundStyle(Theme.accent)
            round("xmark", help: "Close", on: false) { keysNote = nil }
        }
        .padding(.leading, 12)
    }

    private var counting: some View {
        HStack(spacing: 10) {
            Text(countText).font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Pill.ink).frame(minWidth: 26)
            Text("Get ready").font(Theme.sans(12.5, .medium)).foregroundStyle(Pill.dim)
            if app.mode.hasScreen { sourceBadge }
            round("xmark", help: "Cancel", on: false) { app.toggleRecord() }
        }
        .padding(.leading, 10)
    }

    private var countText: String {
        if case .countdown(let n) = app.phase { return "\(n)" }
        return "·"
    }

    private func recording(_ since: Date) -> some View {
        HStack(spacing: 2) {
            // One timer on screen: the notch has it while it is open.
            if !app.notchOpen {
                Circle().fill(Pill.red).frame(width: 8, height: 8).padding(.leading, 10)
                TimelineView(.periodic(from: since, by: 1)) { ctx in
                    let s = max(0, Int(ctx.date.timeIntervalSince(since)))
                    Text("\(s / 60):\(String(format: "%02d", s % 60))")
                        .font(Theme.sans(14, .semibold)).monospacedDigit().foregroundStyle(Pill.ink)
                }
                .frame(width: 52, alignment: .leading).padding(.leading, 6)
            }
            if app.mode.hasScreen { sourceBadge }
            PillKeysLit(screen: app.screen)
            round("arrow.counterclockwise", help: "Start over: this take goes away and the count runs again", on: false) {
                app.restartTake()
            }
            Button { app.toggleRecord() } label: {
                RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 12, height: 12)
                    .frame(width: 38, height: 38).background(Pill.red, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain).padding(.leading, 4).help("Stop (⌘R)")
        }
    }

    private var sourceBadge: some View {
        Label(screen.sourceLabel, systemImage: screen.window == nil ? "display" : "macwindow")
            .font(Theme.sans(12, .medium)).lineLimit(1).frame(maxWidth: 150).fixedSize()
            .foregroundStyle(Pill.ink).padding(.horizontal, 8)
    }

    private var recordButton: some View {
        let missing = app.mode.hasScreen && !screen.canRecord
        let blocked = missing || app.wifiCamera?.ready == false
        return Button { ScreenPill.shared.record() } label: {
            Circle().fill(.white).frame(width: 14, height: 14)
                .frame(width: 38, height: 38).background(Pill.red, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).padding(.leading, 4)
        .disabled(blocked)
        .opacity(blocked ? 0.4 : 1)
        .help(missing ? "Pick a screen or window first" : blocked ? "Wait for the Wi-Fi camera picture" : "Record")
    }

    private var cameraMenu: some View {
        let camera = app.camera
        return TakesMenuButton(help: "Which camera") {
            Image(systemName: app.wifiCamera == nil ? "video" : "wifi").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(app.mode.hasCamera ? Pill.ink : Pill.dim)
                .frame(width: 38, height: 38).contentShape(Circle())
        } content: {
            DevicePanel.cameraRows(mode: app.mode, camera: camera, wireless: app.wifiCamera != nil, choose: { id in
                guard !app.captureFenced else { return }
                if app.wifiCamera != nil { app.selectWiFiCamera(nil) }
                camera.chooseVideo(id)
            }, wifi: wifi.setup, reconnect: wifi.reconnect)
            if let source = app.wifiCamera {
                MenuDivider()
                source.rotationRows(app)
            }
        }
        .takesPopover(item: wifi.$request) { wifi.panel($0) }
        .opacity(app.mode.hasCamera ? 1 : 0.4)
        .disabled(!app.mode.hasCamera)
    }

    @ViewBuilder private var mic: some View {
        if app.wifiCamera != nil, !app.mode.hasScreen {
            Image(systemName: "mic").foregroundStyle(Pill.dim).frame(width: 38, height: 38)
                .help("The Wi-Fi camera records its own sound")
        } else {
            micMenu
        }
    }

    private var micMenu: some View {
        let camera = app.camera
        let wireless = app.wifiCamera != nil
        return TakesMenuButton(help: wireless ? "Screen microphone for sync. The Sony records its own sound." : "Which microphone") {
            VStack(spacing: 3) {
                Image(systemName: "mic").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pill.ink)
                if !wireless {
                    LevelMeter(meter: camera.meter, track: Pill.line, fill: Theme.live)
                        .frame(width: 16, height: 2).clipShape(Capsule())
                }
            }
            .frame(width: 38, height: 38).contentShape(Circle())
        } content: {
            if wireless { MenuLabel("Screen mic for sync · Sony audio on camera") }
            DevicePanel.inputs(camera.audioDevices, selected: camera.audioID, icon: "mic", choose: camera.chooseAudio)
        }
    }

    private var divider: some View {
        Rectangle().fill(Pill.line).frame(width: 1, height: 22).padding(.horizontal, 4)
    }

    private func icon(_ m: Mode) -> String {
        switch m {
        case .cameraScreen: "rectangle.inset.filled.and.person.filled"
        case .screen: "display"
        case .camera: "person.crop.square"
        }
    }

    private func round(_ icon: String, help: String, on: Bool, accent: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? Pill.ink : Pill.dim)
                .frame(width: 38, height: 38)
                .background(on ? (accent ? Theme.accent.opacity(0.55) : Pill.on) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// ⌨ stays lit while the take notes shortcuts.
private struct PillKeysLit: View {
    @ObservedObject var screen: ScreenRecorder
    var body: some View {
        if screen.keysLive {
            Image(systemName: "keyboard").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pill.ink)
                .frame(width: 38, height: 38).background(Pill.on, in: Circle())
                .help("Noting shortcuts and when you type (never the keys)")
        }
    }
}

/// You, round, over every app. Drag it anywhere.
struct PillBubble: View {
    @Environment(AppModel.self) private var app
    let session: AVCaptureSession
    var rotation: CGFloat = 0

    var body: some View {
        let side = ScreenPill.bubbleSize
        // The shadow on a plain circle under the camera: on the camera view itself it came out
        // cut off at the window's edge (2026-10-14).
        ZStack {
            Circle().fill(.black).shadow(color: .black.opacity(0.3), radius: 12, y: 6)
            if let source = app.wifiCamera {
                if let picture = source.previewImage {
                    picture.scaledToFill()
                        .frame(width: side - 8, height: side - 8).clipShape(Circle())
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: source.problem == nil ? "wifi" : "wifi.slash")
                        Text(source.problem == nil ? "Start output\non the Sony" : "Camera offline\nOpen Wi-Fi Camera")
                            .font(Theme.sans(12, .medium)).multilineTextAlignment(.center)
                    }.foregroundStyle(.white)
                }
            } else {
                CameraPreview(session: session, fill: true, rotation: rotation, corner: (side - 8) / 2)
                    .clipShape(Circle())
            }
            Circle().strokeBorder(.white, lineWidth: 3)
        }
        .frame(width: side - 8, height: side - 8)
        .frame(width: ScreenPill.bubbleWindow, height: ScreenPill.bubbleWindow)
    }
}

/// What the screen take records: the whole screen (which one, with more than one) or one app
/// window (2026-10-14: the pill had no way to choose). The window list is fresh when you point at
/// the button.
private struct PillScreenMenu: View {
    @ObservedObject var screen: ScreenRecorder
    let on: Bool

    var body: some View {
        let window = screen.window
        TakesMenuButton(width: 310, help: window?.label ?? screen.display?.name ?? "Pick a screen or window to record") {
            HStack(spacing: 5) {
                Image(systemName: window == nil ? "display" : "macwindow").font(.system(size: 13, weight: .semibold))
                if on {
                    Text(screen.sourceLabel).font(Theme.sans(12, .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
            .foregroundStyle(on ? Pill.ink : Pill.dim)
            .padding(.horizontal, 9).frame(minWidth: 38, maxWidth: on ? 142 : 38).fixedSize().frame(height: 34)
            .background(on ? (screen.canRecord ? Pill.on : Theme.accent) : .clear, in: Capsule())
            .contentShape(Capsule())
        } content: {
            MenuLabel("Whole screen")
            for d in screen.displays {
                MenuButton(d.name, icon: "display", checked: screen.display == d) { screen.choose(d) }
            }
            MenuLabel("One window")
            if screen.windows.isEmpty { MenuLabel("No windows open") }
            for w in screen.windows {
                MenuButton(w.label, icon: "macwindow", checked: w == window) { screen.choose(w) }
            }
        }
        .onHover { if $0 && on { screen.refreshDisplays(); Task { await screen.refreshWindows() } } }
        .opacity(on ? 1 : 0.4)
        .disabled(!on)
    }
}
