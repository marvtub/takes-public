import AppKit
import SwiftUI

/// The native left side of Record stays on the same path under the tab cover.
struct RecordStage: View {
    @Environment(AppModel.self) private var app
    var library: Library
    @ObservedObject var camera: CameraRecorder
    @ObservedObject var screen: ScreenRecorder
    let rightTab: String
    let visible: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var stageSize = CGSize.zero
    @State private var owner = UUID()
    /// How far the notch prompter reaches down into the stage.
    @State private var notchReach: CGFloat = 0

    private var recordOnly: Bool { rightTab == "script" }

    /// The Plugins board can turn a plugin off: draw again without it.
    @AppStorage(Plugins.removedKey) private var pluginsRemoved = ""

    /// How a plugin's stage starts ("React to a video"), in the camera's caption on Record.
    private var stageButtons: AnyView? {
        _ = pluginsRemoved
        guard let doc = library.current, recordOnly, !Plugins.recordHooks.isEmpty else { return nil }
        return AnyView(HStack(spacing: 12) {
            ForEach(Array(Plugins.recordHooks.enumerated()), id: \.offset) { _, h in h.button(app, doc.url) }
        })
    }

    /// A plugin that has the Record stage for this session (Reactions: the clip you react to).
    private var stageHook: RecordHook? {
        _ = pluginsRemoved
        guard app.preview == nil, recordOnly || app.isRecording else { return nil }
        return Plugins.recordStage(library.current?.url)
    }

    private func snapshot() -> StagePillInput {
        let session = library.current?.url
        let notice = session == nil ? app.notice(for: nil) : nil
        return StagePillInput(session: session, orientation: app.wifiCamera?.rotation.orientation ?? camera.orientation, mode: app.mode,
                              lightsDown: app.lightsDown, previewing: app.preview != nil,
                              notice: notice.map { StageNoticeSample(id: $0.id.uuidString, text: $0.path.lastPathComponent) })
    }

    var body: some View {
        let _ = pluginsRemoved
        let idle = visible && !app.captureFenced
        let hook = stageHook
        let plugged = hook.map { _ in
            StageLayout(size: stageSize, top: notchReach, clip: app.stageAspect, vertical: (app.wifiCamera?.rotation.orientation ?? camera.orientation) == .vertical)
        }
        VStack(spacing: 0) {
            ZStack {
                // A plugin's stage (a clip to react to): under the camera, which moves to
                // its corner.
                if let doc = library.current, let hook, let f = plugged {
                    hook.stage(app, doc.url)
                        .frame(width: f.clip.width, height: f.clip.height)
                        .position(x: f.clip.midX, y: f.clip.midY)
                        .transition(.opacity)
                }
                // The live preview stays mounted, even under the player or while paused.
                // Removing its layer while the session stops or starts deadlocks AVFoundation.
                CameraCard(camera: camera, doc: library.current, corner: plugged?.camera, accessory: stageButtons)
                if app.preview != nil {
                    // Dark at once under a file: the player fades in on the stage, not
                    // over the daylight Record page and the camera (2026-10-04).
                    Theme.stage.transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
                if let url = app.preview {
                    // Comments live in the library a file sits in, else in the session.
                    let commentRoot = StyleLib.root(containing: url) ?? library.current?.url
                    Group {
                        if Asset.kind(of: url) == .image, let commentRoot {
                            StillReview(url: url, session: commentRoot).id(url)
                        } else if Asset.kind(of: url) == .image {
                            StillView(url: url)
                        } else if Asset.kind(of: url) == .video, let commentRoot {
                            ReviewPlayer(url: url, session: commentRoot).id(url)
                        } else if PDFStage.handles(url) {
                            PDFStage(url: url).id(url)
                        } else if DocReview.handles(url), let commentRoot {
                            DocReview(url: url, root: commentRoot).id(url)
                        } else {
                            PlayerView(url: url) { app.player = $0 }.id(url)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.stage)
                }
                if app.preview == nil || app.captureFenced {
                    StageOverlayHost(lane: .center) {
                        StageStatus(phase: app.phase, warmedUp: app.warmedUp, permission: app.wifiCamera == nil ? camera.permissionProblem : nil,
                                    error: app.error, countdown: app.stageCountdown, dismiss: { app.error = nil })
                    }
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
            .boardChild("stage.underlay", board: "stage")
            .onGeometryChange(for: CGSize.self) { $0.size } action: { stageSize = $0; app.recordStageSize = $0 }
            .background(NotchReach(reach: $notchReach, open: app.notchOpen))
            .animation(Theme.motion, value: plugged)
            // Daylight while you prepare, dark from the countdown on (AppModel.lightsDown).
            .background(app.lightsDown ? Theme.stage : Theme.canvas)
            .animation(.easeInOut(duration: 0.45), value: app.lightsDown)
            .modifier(StageHoverBar(url: app.preview, session: library.current != nil, paused: camera.paused))
            // Their own views: a toast or a notice redraws only itself (2026-10-02).
            .overlay(alignment: .bottom) { StageToast() }
            .overlay {
                StageOverlayHost(lane: .top) { StageNotice(session: library.current?.url) }
            }
            .modifier(StageNoticeLane(decoration: idle && hook == nil ? Plugins.stageNotice(owner, snapshot) : nil))
            .animation(Theme.motion, value: hook != nil)
            .overlay(alignment: .topLeading) {
                // Assets and Sound: back to the whole list.
                if app.preview != nil, !app.isRecording, rightTab == "assets" || rightTab == "sounds" {
                    Button { app.preview = nil } label: {
                        StagePill(text: rightTab == "assets" ? "All assets" : "All sounds", icon: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .help("Close the file and show the whole list")
                    .padding(12)
                    .transition(.opacity)
                }
            }
            .overlay {
                StageOverlayHost(lane: .bottom) {
                    if app.preview == nil || app.captureFenced {
                        RecordPill(camera: camera, screen: screen, session: library.current?.url, visible: visible,
                                   owner: owner, snapshot: snapshot)
                            .stageMark("section", "stage.pill", in: "bottom")
                            .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                }
            }
            .animation(Theme.motion, value: app.preview)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { if idle { Plugins.stageSource(owner, snapshot) } }
        .onDisappear {
            app.recordStageSize = nil
            if !app.screenPillOpen, app.wifiCamera != nil { app.selectWiFiCamera(nil) }
        }
        // The stage, the pill and its popover all follow the lights.
        .environment(\.colorScheme, app.lightsDown ? .dark : scheme)
    }

}

struct StageStatus: View {
    let phase: Phase
    var warmedUp = false
    var permission: String? = nil
    var error: String? = nil
    var countdown: StageCountdownStyle? = nil
    var dismiss: () -> Void = {}

    var body: some View {
        if case .countdown(let number) = phase, let countdown {
            StageCountdown(number: number, style: countdown)
        } else {
            status.stageMark("section", "stage.overlay", in: "center")
        }
    }

    @ViewBuilder private var status: some View {
        switch phase {
        case .warming:
            // The camera comes on (it was off on the Storyboard): the picture shows, then the count.
            Text(warmedUp ? "Get ready" : "Camera starting…")
                .font(Theme.sans(15, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.black.opacity(0.45), in: .capsule)
                .transition(.opacity)
        case .countdown(let n):
            StageCountdown.number(n)
        case .recording:
            // REC and the screen sit in the camera card's caption.
            EmptyView()
        case .starting, .finishing:
            ProgressView().controlSize(.large).tint(.white)
        case .idle:
            if let p = permission {
                Text(p).foregroundStyle(.white).padding().background(Theme.stage.opacity(0.9), in: .rect(cornerRadius: Theme.radius))
            } else if let e = error {
                Text(e).foregroundStyle(.white).padding().background(Theme.accent, in: .rect(cornerRadius: Theme.radius))
                    .onTapGesture(perform: dismiss)
            }
        }
    }
}

/// The camera as a framed card on the stage, the way a viewfinder sits on a desk: the live picture
/// with soft corner marks, or a resting card while the light is off. Above it, which take is next.
/// (2026-10-03: the stage was a full-bleed navy slab and felt like another app.)
struct CameraCard: View {
    @Environment(AppModel.self) var app
    @ObservedObject var camera: CameraRecorder
    var doc: SessionDoc?
    /// Small, beside a plugin's clip (a reaction: the clip has the stage). Where, on the stage.
    var corner: CGRect?
    private var inCorner: Bool { corner != nil }
    /// Plugin buttons in the caption ("React to a video").
    var accessory: AnyView? = nil
    var body: some View {
        let wifi = app.wifiCamera
        StageCameraFace(orientation: wifi?.rotation.orientation ?? camera.orientation, corner: corner, accessory: accessory,
                        next: (doc?.meta.takes.map(\.number).max() ?? 0) + 1,
                        rolling: app.phase.isRolling, lightsDown: app.lightsDown, mode: app.mode,
                        paused: wifi == nil && camera.paused, format: wifi == nil ? camera.formatDescription : "Wi-Fi · Camera audio",
                        wake: { camera.setPaused(false) }) {
            CameraPreview(session: camera.session, fill: true, rotation: camera.previewRotation, corner: StageCameraFaceMetrics.radius)
                .overlay { if let wifi { WiFiViewfinder(source: wifi) } }
        }
    }
}

enum StageCameraFaceMetrics {
    static let radius: CGFloat = 18
    static let topInset: CGFloat = 56
    static let sideInset: CGFloat = 28
}

/// The frame and caption are shared with the camera-free stage picture.
struct StageCameraFace<Preview: View>: View {
    let orientation: Orientation
    var corner: CGRect? = nil
    var accessory: AnyView? = nil
    let next: Int
    let rolling: Bool
    let lightsDown: Bool
    let mode: Mode
    var paused = false
    var format = ""
    var quiet = false
    var wake: () -> Void = {}
    @ViewBuilder let preview: () -> Preview

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: StageCameraFaceMetrics.radius, style: .continuous) }
    private var ratio: CGFloat { orientation == .vertical ? 9.0 / 16.0 : 16.0 / 9.0 }

    var body: some View {
        ZStack {
                preview()
                if paused {
                    resting.transition(.opacity)
                } else if !lightsDown {
                    FrameMarks().stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .padding(16).allowsHitTesting(false).transition(.opacity)
                }
            }
            .clipShape(shape)
            .background(shape.fill(Theme.stage).shadow(color: lightsDown ? .black.opacity(0.5) : Theme.shadow.opacity(paused ? 0 : 2.2),
                                                       radius: lightsDown ? 30 : 22, y: lightsDown ? 0 : 10))
            .overlay(shape.strokeBorder(rolling ? Theme.danger.opacity(0.7) : Theme.border.opacity(lightsDown ? 0 : 1),
                                        lineWidth: rolling ? 2 : 1))
            // The caption rides on the card's top edge, so the two stay together at any size.
            .overlay(alignment: .topLeading) { if corner == nil { caption.offset(y: -36).transition(.opacity) } }
            .aspectRatio(ratio, contentMode: .fit)
            .stageMark("section", "stage.camera", in: "camera")
            .modifier(Placed(rect: corner))
            .animation(Theme.motion, value: corner)
        .animation(Theme.motion, value: paused)
        .animation(Theme.motion, value: rolling)
    }

    private var caption: some View {
        HStack(spacing: 8) {
            if rolling { LivePill(quiet: quiet) }
            Text("Take \(String(format: "%02d", next))").font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink)
            Text(rolling ? "rolling" : lightsDown ? "about to roll" : "up next")
                .font(Theme.sans(13)).foregroundStyle(Theme.muted)
                .contentTransition(.opacity)
            Spacer(minLength: 8)
            if let accessory, !rolling, !lightsDown { accessory.transition(.opacity) }
            if mode.hasScreen {
                Label(mode.hasCamera ? "Screen too" : "Screen only", systemImage: "display").font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.muted)
            }
            if !format.isEmpty && !paused {
                Text(format).font(Theme.mono(DS.FontSize.xs))
                    .foregroundStyle(Theme.muted).lineLimit(1).help(format)
            }
        }
        .frame(height: 24)
        .padding(.horizontal, 2)
    }

    /// The light is off: a calm, flat card. One line and one quiet button.
    private var resting: some View {
        ZStack {
            Theme.paper.overlay(Theme.accentSoft.opacity(0.55))
            VStack(spacing: 14) {
                ViewThatFits(in: .vertical) {
                    LiveMascot(mood: .idle, size: 44)
                    Color.clear.frame(height: 0)
                }
                Text("Camera off").font(Theme.sans(15, .semibold)).foregroundStyle(Theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
                // A narrow card drops the icon before the words wrap.
                ViewThatFits(in: .horizontal) {
                    turnOn(Label("Turn on", systemImage: "video"))
                    turnOn(Text("Turn on"))
                }
            }
            .padding(.vertical, 20).padding(.horizontal, 12)
        }
    }

    private func turnOn(_ label: some View) -> some View {
        Button(action: wake) { label.lineLimit(1).fixedSize() }
            .buttonStyle(AccentButtonStyle(kind: .quiet))
    }
}

/// Four soft corner marks, like a viewfinder.
struct FrameMarks: Shape {
    var length: CGFloat = 22
    func path(in r: CGRect) -> Path {
        var p = Path()
        let l = min(length, r.width / 4, r.height / 4)
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0),
                               (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
            p.move(to: CGPoint(x: x, y: y + dy * l))
            p.addLine(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + dx * l, y: y))
        }
        return p
    }
}

/// The toast over the stage ("Saved stills/…").
private struct StageToast: View {
    @Environment(AppModel.self) var app
    var body: some View {
        ZStack {
            if let t = app.toast {
                StagePill(text: t, icon: app.toastIcon, accent: true)
                    .boardChild("stage.toast", board: "stage")
                    .padding(.bottom, 64)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(Theme.motion, value: app.toast)
    }
}

/// A file a chat wants to show, when no session is open. With one open, the header shows it
/// (HeaderNotice).
private struct StageNotice: View {
    @Environment(AppModel.self) var app
    let session: URL?
    var body: some View {
        ZStack {
            if session == nil, let n = app.notice(for: nil), !app.isRecording {
                NoticePill(notice: n).stageMark("section", "stage.notice", in: "top")
            }
        }
        .animation(Theme.motion, value: app.notices)
    }
}

/// An audio file on the stage shows its name and the way back while the pointer is over it.
/// The hover lives here: before, it was state of the whole detail view, and each time the
/// pointer crossed the stage edge the whole window built its views again (2026-10-02).
private struct StageHoverBar: ViewModifier {
    @Environment(AppModel.self) var app
    let url: URL?
    let session: Bool
    let paused: Bool
    @State private var hover = false

    private var wanted: Bool {
        guard let url else { return false }
        return Asset.kind(of: url) == .audio || !session
    }

    func body(content: Content) -> some View {
        content
            .onHover { h in
                guard wanted || hover else { return }
                withAnimation(Theme.motion) { hover = h }
            }
            .overlay {
                if let url, wanted, hover {
                    VStack {
                        HStack(spacing: 8) {
                            StagePill(text: url.lastPathComponent, icon: nil)
                            Spacer()
                            if app.canSaveFrame {
                                Button { app.saveFrame() } label: {
                                    StagePill(text: "Save frame", icon: "camera.viewfinder", accent: true)
                                }
                                .buttonStyle(.plain)
                                .help("Save the frame you see as a PNG in stills/ (S)")
                            }
                            Button { app.preview = nil } label: {
                                StagePill(text: paused ? "Back" : "Live camera",
                                          icon: paused ? "xmark" : "video.fill")
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .transition(.opacity)
                }
            }
    }
}

/// Floats on the stage: the time, the record button, the shape, the screen and the devices.
struct RecordPill: View {
    @Environment(AppModel.self) var app
    @ObservedObject var camera: CameraRecorder
    @ObservedObject var screen: ScreenRecorder
    let session: URL?
    let visible: Bool
    let owner: UUID
    let snapshot: () -> StagePillInput
    @State private var devices = false
    private var wifi = WiFiControls()
    @State private var fitted: UUID?
    @AppStorage(Plugins.removedKey) private var pluginsRemoved = ""

    var body: some View {
        let _ = pluginsRemoved
        let wireless = app.wifiCamera != nil
        let cropped = camera.orientation == .vertical && camera.previewCropsToVertical && !camera.paused
        let phone = camera.videoDevices.contains { $0.uniqueID == camera.videoID && !$0.desk && $0.model.hasPrefix("iPhone") }
        let hint = cropped && phone ? ". Hold your iPhone upright before recording." : ""
        let native = StagePillAccessories(orientation: camera.orientation, format: camera.formatDescription + hint,
                                         cropped: cropped,
                                         flip: flip, screen: showScreen) { devicesButton }
        let clock = RecordPillClock(phase: app.phase, meter: camera.meter)
        let mod = visible && !wireless && !app.captureFenced ? Plugins.stagePill(StagePillContext(owner: owner, input: snapshot, part: { id in
            switch id {
            case "stage.meter": AnyView(clock.meterView)
            case "stage.orientation": AnyView(native.orientationButton)
            case "stage.screen": AnyView(native.screenButton)
            case "stage.devices": AnyView(devicesButton)
            default: nil
            }
        })) : nil
        RecordPillFace(phase: app.phase, record: app.toggleRecord) {
            RecordPillClock(phase: app.phase, meter: camera.meter,
                            showsMeter: !wireless && (mod?.decoration == nil || mod?.decoration?.id != fitted))
        } accessories: {
            if let source = app.wifiCamera {
                TakesMenuButton(help: "Auto uses your face angle on this Mac. The picture locks when you press Record.") {
                    HStack(spacing: 4) {
                        Text(source.automatic ? "Auto · \(source.rotation.orientation.rawValue)" : source.rotation.label)
                        Image(systemName: "chevron.down")
                    }.font(Theme.sans(12, .medium)).padding(.horizontal, 8).frame(height: 28)
                } content: { source.rotationRows(app) }
                native.screenButton
                Button(action: wifi.setup) { Label("Wi-Fi Camera", systemImage: "wifi").padding(DS.Space.s8) }
                    .buttonStyle(PillGhostStyle()).help("Connection settings and disconnect")
            } else {
                StagePillLane(decoration: mod?.decoration, native: native, fitted: $fitted)
            }
        }
        .onChange(of: app.captureFenced) { _, on in if on { devices = false; wifi.request = nil } }
        .onChange(of: session) { devices = false; wifi.request = nil }
        .sheet(item: wifi.$request, content: wifi.panel)
    }

    private var devicesButton: some View {
        StageDevicesButton(action: { if !app.captureFenced { devices.toggle() } })
            .takesMenu(isPresented: $devices, width: 270) { [app, camera, screen] in
                DevicePanel.rows(mode: app.mode, camera: camera, screen: screen, wifi: wifi.setup, reconnect: wifi.reconnect)
            }
    }

    private func flip() {
        guard !app.captureFenced else { return }
        camera.orientation = camera.orientation == .vertical ? .horizontal : .vertical
    }

    private func showScreen() {
        guard !app.captureFenced else { return }
        ScreenPill.shared.show(app)
    }
}

struct StagePillAccessories<Devices: View>: View {
    let orientation: Orientation
    var format = ""
    var cropped = false
    var flip: () -> Void = {}
    var screen: () -> Void = {}
    @ViewBuilder let devices: () -> Devices

    var body: some View {
        HStack(spacing: 2) {
            orientationButton
            screenButton
            devices()
        }
    }

    var orientationButton: some View {
        ghost(orientation == .horizontal ? "Horizontal" : cropped ? "Vertical · Cropped" : "Vertical",
              help: "Switch between vertical and horizontal. \(format)", action: flip)
            .stageMark("part", "stage.orientation", in: "bottom", owner: "stage.pill")
    }

    var screenButton: some View {
        ghost("Screen", help: "Record your screen: a small record bar over every app (⌥⌘R)", action: screen)
            .stageMark("part", "stage.screen", in: "bottom", owner: "stage.pill")
    }

    private func ghost(_ text: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(Theme.sans(12, .medium))
                .contentTransition(.opacity)
                .padding(.horizontal, 10).frame(height: 28)
        }
        .buttonStyle(PillGhostStyle())
        .help(help)
    }
}

struct StageDevicesButton: View {
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(PillGhostStyle())
        .help("Camera, microphone and screen")
        .stageMark("part", "stage.devices", in: "bottom", owner: "stage.pill")
    }
}

struct RecordPillFace<Clock: View, Accessories: View>: View {
    let phase: Phase
    var record: () -> Void = {}
    @ViewBuilder let clock: () -> Clock
    @ViewBuilder let accessories: () -> Accessories
    @State private var hover = false

    private var recording: Bool { phase.isRolling }
    private var stoppable: Bool {
        if case .countdown = phase { return true }
        if case .warming = phase { return true }
        return recording
    }

    var body: some View {
        let _ = Perf.body("RecordPill")
        HStack(spacing: 12) {
            clock()
            Button(action: record) {
                ZStack {
                    Circle().strokeBorder(Theme.danger.opacity(recording ? 0.9 : 0.3), lineWidth: 2.5)
                    RoundedRectangle(cornerRadius: recording ? 4 : 15)
                        .fill(Theme.danger)
                        .frame(width: recording ? 16 : 30, height: recording ? 16 : 30)
                }
                .frame(width: 44, height: 44)
                .scaleEffect(hover ? 1.06 : 1)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .disabled(!(phase == .idle || stoppable))
            .help(recording ? "Stop (⌘R)" : "Record (⌘R)")
            .stageMark("part", "stage.record", in: "bottom", owner: "stage.pill")
            accessories()
                .disabled(phase != .idle)
                .opacity(phase != .idle ? 0.35 : 1)
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 8)
        // Paper on the daylight stage; it follows the stage into the dark while you record.
        .background(Capsule().fill(Theme.paper).shadow(color: Theme.shadow.opacity(1.8), radius: 18, y: 6))
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
        .foregroundStyle(Theme.ink)
        .animation(Theme.spring, value: recording)
        .animation(Theme.spring, value: hover)
    }

}

struct RecordPillClock: View {
    let phase: Phase
    let meter: MicMeter
    var elapsed: TimeInterval? = nil
    var showsMeter = true

    private func time(_ elapsed: TimeInterval) -> some View {
        Text(SessionDoc.clock(elapsed))
            .font(Theme.sans(13, .medium).monospacedDigit())
            .frame(minWidth: 44, alignment: .leading)
            .stageMark("part", "stage.clock", in: "bottom", owner: "stage.pill")
    }

    /// The time since you started; the mic level while you wait.
    var body: some View {
        if case .recording(let start) = phase {
            if let elapsed { time(elapsed) }
            else { TimelineView(.periodic(from: start, by: 1)) { time($0.date.timeIntervalSince(start)) } }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text("0:00").font(Theme.sans(13).monospacedDigit()).foregroundStyle(Theme.muted)
                if showsMeter { meterView }
            }
            .frame(minWidth: 44, alignment: .leading)
        }
    }


    var meterView: some View {
        LevelMeter(meter: meter, track: Theme.border, fill: Theme.live)
            .frame(width: 36, height: 3)
            .clipShape(Capsule())
            .help("Microphone level")
            .stageMark("part", "stage.meter", in: "bottom", owner: "stage.pill")
    }
}

extension Phase {
    var isRolling: Bool { if case .recording = self { return true }; return false }
}

extension View {
    func stageMark(_ kind: String, _ id: String, in lane: String, owner: String? = nil, placement: String? = nil) -> some View {
        modifier(BoardMark(kind: kind, id: id, board: "stage", owner: owner, placement: placement))
            .environment(\.boardRegion, BoardRegionName(board: "stage", name: lane))
    }
}

enum StageLane: String, CaseIterable {
    case top, center, bottom

    var alignment: Alignment {
        switch self {
        case .top: .top
        case .center: .center
        case .bottom: .bottom
        }
    }

    var insets: EdgeInsets {
        switch self {
        case .top: EdgeInsets(top: DS.Space.s12, leading: 0, bottom: 0, trailing: 0)
        case .center: EdgeInsets()
        // Preserve the shipped pill's distance from the stage edge.
        case .bottom: EdgeInsets(top: 0, leading: 0, bottom: 18, trailing: 0)
        }
    }
}

/// The overlay borrows the underlay's proposal and takes no space in it.
struct StageOverlayHost<Content: View>: View {
    let lane: StageLane
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: lane.alignment)
            .stageMark("region", lane.rawValue, in: lane.rawValue)
            .padding(lane.insets)
    }
}

/// A plugin's clip on the Record stage with the camera beside it: one group, centred, under the
/// notch prompter and above the record pill. 2026-10-09: the camera sat in the top corner under
/// the prompter, then in a column of its own that left a wide clip small and low.
struct StageLayout: Equatable {
    var clip: CGRect
    var camera: CGRect

    /// `top`: how far the notch prompter reaches into the stage. `clip`: its width over height.
    init(size: CGSize, top: CGFloat, clip a: CGFloat, vertical: Bool) {
        let side: CGFloat = 28, gap: CGFloat = 20, caption: CGFloat = 40
        let top = max(56, top + caption), bottom: CGFloat = 96
        let w = max(1, size.width - 2 * side), h = max(1, size.height - top - bottom)
        let camW: CGFloat = vertical ? 130 : 220
        let camH = camW / (vertical ? 9.0 / 16.0 : 16.0 / 9.0)
        let a = max(0.2, a)
        let clipW = max(1, min(w - camW - gap, h * a))
        let clipH = clipW / a
        let x = side + (w - clipW - gap - camW) / 2
        // Centred on the whole stage, and lower only as far as the prompter needs.
        let y = max(top, 56 + max(0, size.height - 56 - bottom - clipH) / 2)
        self.clip = CGRect(x: x, y: y, width: clipW, height: clipH)
        self.camera = CGRect(x: x + clipW + gap, y: y, width: camW, height: camH)
    }
}

/// The camera card: full stage, or at a place a plugin's layout gave it.
private struct Placed: ViewModifier {
    let rect: CGRect?
    func body(content: Content) -> some View {
        if let r = rect {
            content.frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, StageCameraFaceMetrics.sideInset)
                .padding(.top, StageCameraFaceMetrics.topInset).padding(.bottom, 96)  // the record pill sits below
        }
    }
}
