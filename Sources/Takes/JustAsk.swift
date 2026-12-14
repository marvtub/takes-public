import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// Two silent movies ship with Takes. The first six seconds of the edit are the same take.
// A nil selection is the looping welcome, not the Original button on the result.
enum SamplePart: String, CaseIterable {
    case original = "Original", captions = "Captions", map = "Map"
    var file: String { self == .original ? "svalbard" : "svalbard-edit" }
    var start: CMTime { CMTime(seconds: self == .map ? 6 : 0, preferredTimescale: 30) }
}

extension Onboarding {
    func matchStyle() {
        matching = true; ownStage = true; look = nil
        go(3)
    }

    func chooseVideo(app: AppModel, fromHome: Bool = false) {
        guard !importing, let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        panel.message = "Takes copies the video into a new session. Your original stays where it is."
        panel.prompt = "Use Video"
        let id = visit
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let url = panel.url else { return }
            Task { if id == self.visit { await self.importVideo(url, app: app, fromHome: fromHome) } }
        }
    }

    /// Stage the copy on the library's volume. A failed copy, Skip, or switching libraries
    /// during the copy must not leave a session behind or steal the selection later.
    func importVideo(_ url: URL, app: AppModel, fromHome: Bool = false) async {
        let id = visit, root = app.library.root, project = app.library.selectedProject
        func stillHere() -> Bool {
            guard visit == id, root == app.library.root, !app.captureFenced else { return false }
            if fromHome {
                return !shown && app.board == nil && app.library.selectedSessions.isEmpty && project == app.library.selectedProject
            }
            return shown && page == 0
        }
        guard !importing, stillHere() else { return }
        importing = true; importError = nil
        defer { if visit == id { importing = false } }
        let fm = FileManager.default
        let tmp = root.appending(path: ".import-\(UUID().uuidString).\(url.pathExtension)")
        defer { try? fm.removeItem(at: tmp) }
        do {
            let video = AVURLAsset(url: url)
            guard try await !video.loadTracks(withMediaType: .video).isEmpty,
                  try await video.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
            let duration = try await video.load(.duration).seconds
            guard stillHere() else { return }
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.copyItem(at: url, to: tmp)
            }.value
            guard stillHere() else { return }
            // Keep the user's work separate from the optional Start here demo.
            let library = app.library
            if library.selectedProject?.lastPathComponent == Demo.project { library.createProject("Inbox") }
            guard let doc = library.createSession() else { throw CocoaError(.fileWriteUnknown) }
            let title = url.deletingPathExtension().lastPathComponent
            let file = SessionDoc.takeFile(number: 1, slug: "", kind: .camera, ext: url.pathExtension.lowercased())
            try fm.moveItem(at: tmp, to: doc.url.appending(path: file))
            app.rename(doc, to: title)
            let take = Take(number: 1, kind: .camera, file: file, startedAt: Date(),
                            duration: duration.isFinite ? duration : nil, keeper: true)
            doc.addTakes([take], prepare: !AppModel.testing)
            Plugins.emit("take_added", AppModel.takeAdded(doc, 1, source: "import"))
            library.reload()
            if fromHome {
                app.chats.onRecord = false
                SessionMode.set(.record)
                app.jump(to: doc.fileURL(take), at: 0)
            } else {
                FirstTake.open(doc.url, .assets, chat: true, app: app)
                app.jump(to: doc.fileURL(take), at: nil)
                app.chats.chat(doc.url).draft = "Trim long pauses and add captions to take 1."
                finish()
            }
        } catch {
            if visit == id { importError = "Takes couldn’t import that video. Try a playable MP4 or MOV." }
        }
    }
}

/// The sample request is a button, not a chat field. It works offline and needs no sign-in.
struct JustAsk: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    let flow: Onboarding
    @State private var sending = false
    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var ended = false
    @State private var boundary: Any?
    @State private var poster: NSImage?
    @State private var failed = false
    private var sent: Bool { flow.sample != nil }
    private var part: SamplePart { flow.sample ?? .original }
    private enum Layout {
        static let width: CGFloat = 910, height: CGFloat = 532, column: CGFloat = 372
        static let film: CGFloat = 218, title: CGFloat = 62, friend: CGFloat = 68
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        HStack(spacing: 0) {
            postcard.frame(width: Layout.width / 2).arrive(0)
            copy.frame(width: Layout.column, alignment: .leading).padding(.leading, DS.Space.s20)
            Spacer(minLength: 0)
        }
        .frame(width: Layout.width, height: Layout.height)
        .background(RadialGradient(colors: [Theme.accent.opacity(0.23), .clear], center: UnitPoint(x: 0.21, y: 0.5), startRadius: 0, endRadius: Layout.width * 0.47))
        .overlay(alignment: .top) { topBar }
        .clipShape(shape).overlay(shape.strokeBorder(Theme.border))
        .cardShadow(shape, fill: Theme.paper, radius: DS.Space.s32, y: DS.Space.s16)
        .foregroundStyle(Theme.ink)
        .onAppear { load(autoplay: !still) }
        .onDisappear { stop() }
        .onChange(of: flow.shown) { _, shown in if !shown { stop() } }
        .onChange(of: still) { _, reduced in if reduced { pause() } }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { note in
            if let item = note.object as? AVPlayerItem, item === player?.currentItem { stop(); failed = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in pause() }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            if !sent && playing { player?.seek(to: .zero); player?.play() }
            else { pause(); ended = true }
        }
        .task(id: sending) {
            guard sending else { return }
            if !still { try? await Task.sleep(for: .milliseconds(520)) }
            guard !Task.isCancelled, flow.shown else { return }
            sending = false
            choose(.captions)
        }
    }

    private var topBar: some View {
        ZStack {
            HStack(spacing: DS.Space.s6) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: DS.Space.s20, height: DS.Space.s20)
                Text("Takes").font(Theme.display(DS.FontSize.displaySm, .heavy))
            }
            HStack {
                if sent { Button("Back") { choose(nil) }.disabled(flow.importing) }
                Spacer()
                Button("Skip intro") { flow.finish() }.keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.muted).font(Theme.sans(DS.FontSize.body, .medium))
        }.padding(DS.Space.s20)
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            Mascot(size: Layout.friend, artwork: flow.mascot).arrive(1)
            VStack(alignment: .leading, spacing: -DS.Space.s8) {
                Text(sent ? "You asked." : "You ask.")
                Text(sent ? "Takes edited." : "Takes edits.").foregroundStyle(Theme.accentInk)
                    .overlay(alignment: .bottom) {
                        Path { p in
                            p.move(to: .init(x: 0, y: 6)); p.addQuadCurve(to: .init(x: 240, y: 6), control: .init(x: 112, y: -3))
                            p.move(to: .init(x: 56, y: 9)); p.addQuadCurve(to: .init(x: 198, y: 8), control: .init(x: 112, y: 5))
                        }.stroke(Theme.accent, lineWidth: 2).frame(height: DS.Space.s8)
                    }
            }
            .font(Theme.display(Layout.title, .heavy)).tracking(-DS.Space.s2).lineLimit(1).minimumScaleFactor(0.8)
            .arrive(2)
            Text(failed ? "The sample isn’t available. You can still start with your own clip." : sent ? "See how the captions follow the speaker, then jump to the map." : "Send this message to see what Takes can do with a travel clip.")
                .font(Theme.sans(DS.FontSize.xl)).foregroundStyle(Theme.muted)
                .lineSpacing(DS.Space.s4).fixedSize(horizontal: false, vertical: true).arrive(3)
            VStack(alignment: .leading, spacing: DS.Space.s16) {
                if !sent && !failed { request }
                HStack(spacing: DS.Space.s16) {
                    Button(flow.importing ? "Copying video…" : "Use my own video") { flow.chooseVideo(app: app) }
                        .buttonStyle(AccentButtonStyle(kind: sent || failed ? .accent : .quiet))
                    if sent {
                        Button("Match a style") { flow.matchStyle() }
                    } else {
                        Button("Start with an idea") { flow.go(1) }
                    }
                }
                .buttonStyle(.plain).font(Theme.sans(DS.FontSize.body, .medium)).foregroundStyle(Theme.muted)
                if let error = flow.importError { Text(error).font(Theme.sans(DS.FontSize.sm)).foregroundStyle(Theme.muted) }
            }
            .disabled(sending || flow.importing).arrive(4)
            if !sent && !failed && !sending && !flow.importing && flow.importError == nil && TextSize.shared.factor == 1 {
                Text("try it  ⤴").font(Theme.hand(DS.FontSize.displayMd)).foregroundStyle(Theme.accentInk)
                    .rotationEffect(.degrees(-8)).frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, DS.Space.s12).offset(y: -DS.Space.s32 - DS.Space.s12)
                    .frame(height: 0).accessibilityHidden(true).allowsHitTesting(false).arrive(5)
            }
        }
    }

    private var request: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        return Button { sending = true } label: {
            HStack(spacing: DS.Space.s16) {
                Text(sending ? "Showing the edit…" : "Add captions and show Svalbard on a map.")
                    .font(Theme.sans(DS.FontSize.xl)).multilineTextAlignment(.leading).lineSpacing(DS.Space.s2)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: sending ? "sparkles" : "arrow.up").font(Theme.sans(DS.FontSize.xl, .bold))
                    .foregroundStyle(.white).padding(DS.Space.s12).background(Theme.accent, in: Circle())
            }
            .padding(DS.Space.s16).background(Theme.raised, in: shape)
            .overlay(shape.strokeBorder(Theme.accent.opacity(0.6)))
            .background(shape.stroke(Theme.accentSoft, lineWidth: DS.Space.s6))
            .contentShape(shape)
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
        .accessibilityLabel("Try the sample edit: add captions and show Svalbard on a map")
        .help("Show the example edit. Nothing gets sent online.")
    }

    private var postcard: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        return ZStack {
            if !sent {
                shape.fill(Theme.paper).rotationEffect(.degrees(6)).offset(x: DS.Space.s8)
                Image(systemName: "paperplane").font(.system(size: DS.FontSize.displayXl, weight: .light))
                    .foregroundStyle(Theme.accent).offset(x: Layout.film * 0.79, y: -Layout.film * 0.82)
                    .accessibilityHidden(true)
            }
            ZStack {
                Theme.stage
                if let poster { Image(nsImage: poster).resizable().scaledToFill() }
                if let player { StylePlayerLayer(player: player).allowsHitTesting(false) }
                if failed { Text("Sample unavailable").foregroundStyle(.white) }
            }
            .overlay(alignment: .top) { filmControls }
            .clipShape(shape).overlay(shape.strokeBorder(Theme.paper, lineWidth: DS.Space.s4))
            .rotationEffect(.degrees(sent ? 0 : -4))
        }
        .frame(width: Layout.film, height: Layout.film * 16 / 9)
        .cardShadow(shape, fill: Theme.paper, radius: DS.Space.s24, y: DS.Space.s16)
        .overlay(alignment: .bottomTrailing) {
            if !sent {
                HStack(spacing: DS.Space.s12) {
                    Image(systemName: "film").foregroundStyle(Theme.accentInk).padding(DS.Space.s10).background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.r10))
                    VStack(alignment: .leading, spacing: DS.Space.s2) {
                        Text("Svalbard.mp4").font(Theme.sans(DS.FontSize.lg, .semibold))
                        Text("6 seconds · Muted").font(Theme.sans(DS.FontSize.xs)).foregroundStyle(Theme.muted)
                    }
                }.padding(DS.Space.s12).background(Theme.paper, in: shape).shadow(color: Theme.shadow, radius: DS.Space.s12, y: DS.Space.s6)
                    .rotationEffect(.degrees(5)).offset(x: Layout.friend, y: -DS.Space.s28)
            }
        }
        .overlay(alignment: .bottom) {
            if sent {
                TakesSwitch(selection: Binding(get: { part }, set: { choose($0) }), options: SamplePart.allCases.map { ($0, $0.rawValue) })
                    .fixedSize().offset(y: DS.Space.s28 + DS.Space.s12)
            }
        }
    }

    private var filmControls: some View {
        HStack {
            if !sent {
                Text("Sample take").font(Theme.sans(DS.FontSize.xs, .semibold))
                    .padding(DS.Space.s8).background(Theme.stage.opacity(0.72), in: Capsule())
            }
            Spacer()
            if !failed {
                Button {
                    if playing { pause() }
                    else if ended { choose(part == .original ? .original : .captions) }
                    else { play() }
                } label: {
                    Image(systemName: playing ? "pause.fill" : ended ? "arrow.counterclockwise" : "play.fill")
                        .font(.system(size: DS.FontSize.md)).frame(width: DS.Space.s32, height: DS.Space.s32)
                        .background(Theme.stage.opacity(0.72), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause sample" : ended ? "Replay sample" : "Play sample")
            }
        }.foregroundStyle(.white).padding(DS.Space.s12)
    }

    private func choose(_ next: SamplePart?) {
        withAnimation(still ? nil : Theme.motion) { flow.sample = next }
        load(autoplay: next != nil || !still)
    }

    private func load(autoplay: Bool) {
        stop(); ended = false
        poster = flow.media.flatMap { NSImage(contentsOf: $0.appending(path: part.file + ".jpg")) }
        guard let url = flow.media?.appending(path: part.file + ".mp4"), FileManager.default.fileExists(atPath: url.path) else { failed = true; return }
        failed = false
        let p = AVPlayer(url: url)
        p.isMuted = true; p.preventsDisplaySleepDuringVideoPlayback = false
        player = p
        if part == .map { p.seek(to: part.start, toleranceBefore: .zero, toleranceAfter: .zero) }
        if part == .captions {
            boundary = p.addBoundaryTimeObserver(forTimes: [NSValue(time: SamplePart.map.start)], queue: .main) { [weak p] in
                MainActor.assumeIsolated { if let p, p === player { flow.sample = .map } }
            }
        }
        if autoplay { play() }
    }

    private func play() { player?.play(); playing = true }
    private func pause() { player?.pause(); playing = false }
    private func stop() {
        pause()
        if let boundary { player?.removeTimeObserver(boundary); self.boundary = nil }
        player = nil
    }
}
