import AppKit
import SwiftUI

// The start screen's parts (Start.swift has what they do): the field with the mic and the @ list,
// the examples that come after 5 s in the empty field, the videos to continue, and the thread when
// Takes asks or answers.

/// A frame of a video, filling its box. A film mark until it is there, or when there is none.
struct StartPicture: View {
    let video: URL?
    @State private var image: NSImage?

    var body: some View {
        Theme.surface
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill() }
                else { Image(systemName: "film").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.faint) }
            }
            .clipped()
            .task(id: video) {
                image = nil
                guard let video else { return }
                let frame = await Thumbs.shared.image(Asset.at(video))
                if !Task.isCancelled { image = frame }
            }
    }
}

/// The field, and the line under it: Record and Import footage, or the examples.
struct StartField: View {
    @Bindable var flow: StartFlow
    var micOff = false
    var importing = false
    var record: () -> Void = {}
    var importFootage: () -> Void = {}
    var toast: (String) -> Void = { _ in }
    /// A picture test: pi's models with no pi on this Mac.
    var previewModels: [ChatModel]? = nil
    @StateObject private var dictation = Dictation()
    @State private var focused = false

    /// When the examples may come: you are in the empty field and Takes has not asked or answered.
    private var idle: Bool { focused && flow.draft.isEmpty && !flow.talking && !dictation.active }

    var body: some View {
        VStack(spacing: 14) {
            if let request = flow.retryDraft, flow.stage == .idle || flow.stage == .answering {
                Button { flow.restoreRetry() } label: {
                    Label("Restore draft: \(request)", systemImage: "arrow.uturn.backward")
                        .lineLimit(1).font(Theme.sans(12, .medium))
                }
                .buttonStyle(StartChipStyle())
                .help("Put this message back in the box. Your current draft stays available here.")
                .disabled(dictation.active || dictation.starting)
            }
            ChatField(draft: $flow.draft, focused: $focused, dictation: dictation,
                      placeholder: dictation.active ? "Listening…" : flow.talking ? "Reply to \(NimoPose.assistantName)" : "A new video, an edit, a post… or @ a video",
                      running: flow.thinking || (flow.talking && flow.chat?.running == true),
                      canSend: flow.canSend && !flow.thinking && !(flow.talking && flow.chat?.running == true), micOff: micOff,
                      stopHelp: "Stop and start over",
                      send: { flow.send() }, stop: { flow.startOver() },
                      mentions: flow.picker, startLabel: flow.talking ? "Send" : "Ask Takes",
                      accessory: flow.chat.map { AnyView(StartAgent(chat: $0, flow: flow, previewModels: previewModels)) },
                      voiceTitles: { flow.videos.prefix(12).map(\.title) })
            // One line of fixed height: the examples take the place of the two links, and nothing under it moves.
            if !flow.talking { welcomeLinks }
        }
        .task(id: idle) {
            guard idle else { withAnimation(Theme.motion) { flow.examples = [] }; return }
            try? await Task.sleep(for: .seconds(StartExamples.wait))
            guard !Task.isCancelled, idle else { return }
            withAnimation(Theme.spring) { flow.examples = StartExamples.make(flow.videos) }
        }
        .onChange(of: flow.focusToken) { _, _ in focused = true }
        .onChange(of: dictation.problem) { _, why in if let why { toast(why) } }
    }

    private var welcomeLinks: some View {
            ZStack {
                if !flow.examples.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(flow.examples) { e in
                            Button { flow.use(e); focused = true } label: {
                                HStack(spacing: 6) {
                                    if let v = e.video {
                                        StartPicture(video: v.picture).frame(width: 18, height: 18).clipShape(RoundedRectangle(cornerRadius: 5))
                                    }
                                    Text(e.label).lineLimit(1)
                                }
                                .font(Theme.sans(12, .medium)).foregroundStyle(Theme.ink)
                                .padding(.leading, e.video == nil ? 11 : 5).padding(.trailing, 11).frame(height: 28)
                                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                            .help(e.why)
                        }
                    }
                    .transition(.opacity.combined(with: .offset(y: 4)))
                } else {
                    HStack(spacing: 18) {
                        link("Record", "video", help: "Set up a take (⌘R)", action: record)
                        link(importing ? "Copying video…" : "Import footage", "arrow.down.to.line",
                             help: "Start from a video you already have", action: importFootage)
                    }
                    .disabled(importing)
                    .transition(.opacity)
                }
            }
            .frame(height: 28)
    }

    private func link(_ title: String, _ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(help)
    }
}

/// Home keeps the current agent's mark beside the mic, even while talking.
struct StartAgent: View {
    var chat: ClaudeChat
    var flow: StartFlow
    var previewModels: [ChatModel]? = nil
    @State private var open = false
    @State private var pending: ChatAgent?
    @AppStorage("chatAgent") private var agentRaw = ChatAgent.claude.rawValue
    @AppStorage("chatModel.claude") private var claudeModel = ""
    @AppStorage("chatModel.codex") private var codexModel = ""
    @AppStorage("chatModel.pi") private var piModel = ""
    @AppStorage("piModels") private var piModels = Data()

    var body: some View {
        let _ = (agentRaw, claudeModel, codexModel, piModel, piModels)  // redraw when a setting changes
        let agent = chat.agent
        Button { open.toggle() } label: {
            Group {
                if let mark = AgentMark.image(agent.name) {
                    Image(nsImage: mark.image).renderingMode(mark.tint == nil ? .original : .template)
                        .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .foregroundStyle(mark.tint ?? Theme.ink)
                        .frame(width: DS.Space.s16, height: DS.Space.s16)
                } else {
                    Image(systemName: "sparkles").foregroundStyle(Theme.muted)
                }
            }
            .frame(width: DS.Space.s28, height: DS.Space.s28)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .help("\(agent.name) · \(agent.model.name)")
        .accessibilityLabel("Choose agent and model: \(agent.name), \(agent.model.name)")
        .takesPopover(isPresented: $open) {
            AgentCard(chat: chat, previewModels: previewModels, pickAgent: { next in
                if flow.talking {
                    open = false
                    pending = next
                } else {
                    select(next)
                }
            }) { open = false }
        }
        .sheet(item: $pending) { next in
            TakesConfirm(title: "Switch to \(next.name)?",
                         message: "This starts a new conversation. Your draft stays in the field.",
                         confirm: "Switch", onConfirm: {
                pending = nil
                select(next)
            }, onCancel: { pending = nil })
        }
        .onChange(of: agentRaw) { _, _ in follow() }
        .onAppear { follow() }
    }

    private func select(_ next: ChatAgent) {
        guard !chat.running, next != chat.agent else { return }
        if flow.talking { flow.startOver() }
        flow.agentPicked = true
        chat.switchAgent(to: next)
    }

    /// The start chat's last answer may be from the agent you had before (a pick in Settings or in
    /// a video's chat): it starts new, so the field shows the agent the next message goes to.
    private func follow() {
        if !flow.talking, !chat.running, chat.agent != ChatAgent.current { chat.reset() }
    }
}

/// "Continue a video": a small pile of pictures. A click opens your videos; a click on one tags it in the field.
struct StartContinue: View {
    var flow: StartFlow
    let videos: [StartVideo]

    var body: some View {
        let open = flow.showsVideos
        VStack(spacing: 16) {
            Button { withAnimation(Theme.spring) { flow.showsVideos.toggle() } } label: {
                HStack(spacing: 8) {
                    HStack(spacing: -7) {
                        ForEach(videos.prefix(3)) { v in
                            StartPicture(video: v.picture).frame(width: 22, height: 22).clipShape(Circle())
                                .overlay(Circle().strokeBorder(Theme.paper, lineWidth: 1.5))
                        }
                    }
                    Text("Continue a video").font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.muted)
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help(open ? "Hide your videos" : "Your open videos: click one to tag it in the field")
            if open {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(videos.prefix(4)) { v in card(v) }
                }
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
    }

    private func card(_ v: StartVideo) -> some View {
        let on = flow.isTagged(v)
        return Button { flow.toggle(v); flow.focusToken += 1 } label: {
            VStack(alignment: .leading, spacing: 6) {
                StartPicture(video: v.picture).frame(width: 136, height: 85)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(on ? Theme.accent : Theme.border, lineWidth: on ? 2 : 1))
                    .overlay(alignment: .topTrailing) {
                        if on {
                            Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 18, height: 18).background(Theme.accent, in: Circle()).padding(6)
                        }
                    }
                Text(v.title).font(Theme.sans(12, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(v.status).font(Theme.sans(11)).foregroundStyle(Theme.muted)
            }
            .frame(width: 136, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(on ? "Take the tag out of the field" : "Tag this video in the field")
    }
}

/// After you send: your message on the right, and under it what Takes does with it: it reads it,
/// it asks which video, or it answers.
struct StartThread: View {
    var flow: StartFlow
    let sessionURLs: Set<URL>

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let chat = flow.chat, flow.stage == .answering || flow.continuing {
                StartAnswerView(chat: chat, flow: flow, sessionURLs: sessionURLs)
                    .id(ObjectIdentifier(chat))
            }
            if flow.stage != .answering || flow.chat == nil {
                StartBubble(text: flow.asked)
            }
            if case .asking(let question, let options) = flow.stage {
                VStack(alignment: .leading, spacing: 10) {
                    Text(question).font(Theme.sans(14)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    // Side by side when they fit, else one under the other.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { answers(options) }
                        VStack(alignment: .leading, spacing: 6) { answers(options) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func answers(_ options: [StartFlow.Option]) -> some View {
        ForEach(options) { o in
            Button { flow.pick(o) } label: { Text(o.label).lineLimit(1) }
                .buttonStyle(StartChipStyle())
        }
    }
}

/// Your message in the thread.
struct StartBubble: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.sans(15)).foregroundStyle(Theme.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .frame(maxWidth: 560, alignment: .trailing).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// One face for the conversation. The badge stays put when the transcript scrolls.
struct StartNimo: View {
    let mood: LiveMascot.Mood
    var tool: String?
    var win: NimoWin?
    @Environment(\.accessibilityReduceMotion) private var still

    // Home routes the question before a chat exists. A choice waits for the user, not the agent.
    static func mood(_ stage: StartFlow.Stage, chat: LiveMascot.Mood?) -> LiveMascot.Mood {
        switch stage {
        case .idle, .asking: .idle
        case .thinking: .thinking
        case .answering: chat ?? .thinking
        }
    }

    private var pose: NimoPose { win?.pose ?? .activity(mood, tool: tool) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: -5) {
            NimoPortrait(pose: pose, platforms: win?.platforms ?? []).zIndex(1)
            VStack(spacing: 2) {
                Text(NimoPose.assistantName).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink)
                if pose != .idle {
                    HStack(spacing: 4) {
                        if pose.isWin { Image(systemName: "checkmark.circle").foregroundStyle(Theme.live) }
                        Text(pose.rawValue).contentTransition(.opacity)
                    }
                    .font(Theme.sans(12, .medium)).foregroundStyle(Theme.muted)
                }
            }
            .lineLimit(1).padding(.horizontal, 11).padding(.top, 9).padding(.bottom, 6)
            .background(Theme.paper, in: shape)
            .overlay(shape.strokeBorder(pose.isWin ? Theme.live.opacity(0.3) : Theme.border.opacity(0.65)))
            .cardShadow(shape, fill: Theme.paper, radius: 5, y: 2)
            .animation(still ? nil : Theme.spring, value: pose)
        }
        .frame(height: 102, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pose.spokenLabel)
    }

}

/// The same artwork fits the existing header when a request leaves Home.
struct NimoPortrait: View {
    let pose: NimoPose
    let platforms: [String]
    var size: CGFloat = 58
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    private static let softBlue = [Theme.dynamic(0xd1dff6, 0x344669), Theme.dynamic(0xdce8fa, 0x304162),
                                   Theme.dynamic(0xedf4ff, 0x273753), Theme.dynamic(0xf7faff, 0x202c44)]

    var body: some View {
        NimoActor(pose: pose, still: still).frame(width: size - 1, height: size - 1)
            .frame(width: size, height: size)
            .background {
                Circle().fill(RadialGradient(colors: Self.softBlue,
                    center: UnitPoint(x: 0.52, y: 0.32), startRadius: 0, endRadius: size * 0.8))
                    .overlay(Circle().strokeBorder(.white.opacity(scheme == .dark ? 0.09 : 0.5)))
            }
            .overlay { if pose == .post { logos } }
            .cardShadow(Circle(), fill: Theme.paper, radius: 7, y: 3)
            .accessibilityHidden(true)
    }

    private var logos: some View {
        ZStack {
            ForEach(Array(platforms.prefix(3).enumerated()), id: \.element) { index, platform in
                PlatformLogo(platform: platform, size: size * 0.28)
                    .background(Theme.paper, in: RoundedRectangle(cornerRadius: 4))
                    .modifier(NimoLogoMotion(still: still, index: index))
                    .offset(x: [-0.41,0.40,0.34][index] * size, y: [-0.10,-0.19,0.26][index] * size)
            }
        }
    }
}

private struct NimoLogoMotion: ViewModifier {
    let still: Bool
    let index: Int
    @State private var visible = false
    func body(content: Content) -> some View {
        content.opacity(still || visible ? 1 : 0).scaleEffect(still || visible ? 1 : 0.35)
            .task(id: still) {
                guard !still else { return }
                do {
                    try await Task.sleep(for: .milliseconds(index * 110))
                    withAnimation(Theme.spring) { visible = true }
                    try await Task.sleep(for: .milliseconds(1050))
                    withAnimation(.easeOut(duration: 0.18)) { visible = false }
                } catch { return }
            }
    }
}

/// A quiet button in the thread: an answer to "Which video?", a next step.
struct StartChipStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.sans(12.5, .semibold)).foregroundStyle(Theme.ink)
            .padding(.horizontal, 12).frame(height: 28)
            .background(hover ? Theme.surface : Theme.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hover = $0 }
            .animation(Theme.motion, value: hover)
    }
}

struct StartHistory {
    let rows: [ChatMessage]
    let earlier: Int
    let hasUser: Bool
    let lastReply: ChatMessage?

    @MainActor init(_ messages: [ChatMessage], limit: Int = ChatRows.first) {
        var count = 0
        var user = false
        var reply: ChatMessage?
        var recent: [ChatMessage] = []
        for message in messages.reversed() where message.role != .tool {
            count += 1
            if recent.count < limit { recent.append(message) }
            if message.role == .user { user = true }
            if reply == nil, message.role == .claude { reply = message }
        }
        rows = recent.reversed()
        earlier = count - rows.count
        hasUser = user
        lastReply = reply
    }
}

/// Keep earlier turns on screen while the next request is being routed.
struct StartAnswerView: View {
    let chat: ClaudeChat
    var flow: StartFlow
    let sessionURLs: Set<URL>

    @State private var limit = ChatRows.first
    @Environment(StartScroll.self) private var scroll: StartScroll?

    var body: some View {
        let history = StartHistory(chat.messages, limit: limit)
        let said = history.rows
        let last = history.lastReply
        VStack(alignment: .leading, spacing: 26) {
            if history.earlier > 0 {
                Button {
                    scroll?.prepending = true
                    limit += ChatRows.page
                } label: {
                    Label("Show earlier messages", systemImage: "arrow.up")
                }
                .buttonStyle(StartChipStyle())
                .frame(maxWidth: .infinity)
            }
            if flow.stage == .answering && !history.hasUser { StartBubble(text: flow.asked) }
            ForEach(said) { m in
                switch m.role {
                case .user:
                    StartBubble(text: m.text)
                case .error:
                    Text(m.text).font(Theme.sans(13)).foregroundStyle(Theme.muted)
                default:
                    // The cards open and the next steps send only when the answer is all there.
                    StartReply(text: m.text, live: !chat.running && !flow.continuing && m.id == said.last?.id,
                               open: flow.open, follow: flow.follow, preview: flow.preview)
                }
            }
        }
        .onAppear { scroll?.open(chat) }
        .task(id: chat.running ? nil : last?.id) {
            guard !chat.running, let last else { return }
            let known = sessionURLs
            let clip = await Task.detached(priority: .userInitiated) { StartClip.resolve(last.text, sessions: known) }.value
            if !Task.isCancelled { flow.preview.show(clip) }
        }
    }
}

/// One answer: the words, then a picture card for each video or post it ranks, then the next steps.
struct StartReply: View {
    let text: String
    var live = true
    var open: (URL) -> Void = { _ in }
    var follow: (String) -> Void = { _ in }
    var preview: StartPreview? = nil
    @Environment(\.openURL) private var openURL

    var body: some View {
        let parts = StartAnswer.split(text)
        let path = parts.cards.count == 1 ? parts.cards.first?.session?.standardizedFileURL : nil
        let beside = path != nil && (path == preview?.clip?.session || path == preview?.clip?.file)
        VStack(alignment: .leading, spacing: 14) {
            if !parts.words.isEmpty {
                ChatReply(text: beside ? StartMoment.links(parts.words) : parts.words)
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.scheme == "takes-moment" else { openURL(url); return .handled }
                        if beside, url.host == "seek", let time = Int(url.lastPathComponent) { preview?.seek(time) }
                        return .handled
                    })
            }
            if !beside, !parts.cards.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(parts.cards) { card in StartCardView(card: card, open: open) }
                    }
                }.scrollBounceBehavior(.basedOnSize)
            }
            if live, !parts.next.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { steps(parts.next) }
                    VStack(alignment: .leading, spacing: 6) { steps(parts.next) }
                }
            }
        }
    }

    private func steps(_ next: [String]) -> some View {
        ForEach(next, id: \.self) { step in
            Button { follow(step) } label: { Text(step).lineLimit(1) }
                .buttonStyle(StartChipStyle())
                .help("Send this as a request")
        }
    }
}

/// A ranked video or post: its place, a frame of the video (a plain tile for a post with none),
/// the number over it and the title under it.
struct StartCardView: View {
    let card: StartCard
    var open: (URL) -> Void = { _ in }
    /// The session the card's path is, or is in. Nil: a post with no session, or a path that is not one.
    @State private var session: URL?
    @State private var video: URL?
    @State private var name = ""

    var body: some View {
        Button { if let session { open(session) } } label: { face }
            .buttonStyle(PressStyle())
            .disabled(session == nil)
            .help(session == nil ? (name.isEmpty ? card.title : name) : "Open this video")
    }

    private var face: some View {
        let parts = card.parts
        return VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomLeading) {
                if video != nil {
                    StartPicture(video: video)
                    LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .center, endPoint: .bottom)
                } else {
                    LinearGradient(colors: [Theme.accent, Theme.accentInk], startPoint: .top, endPoint: .bottom)
                }
                (Text(parts.number).font(Theme.display(17)) + Text(parts.number.isEmpty ? parts.unit : " " + parts.unit).font(Theme.sans(11.5, .medium)))
                    .foregroundStyle(.white).monospacedDigit().lineLimit(1)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
            .frame(width: 186, height: 105)
            .overlay(alignment: .topLeading) {
                Text("\(card.rank)").font(Theme.sans(11, .bold)).monospacedDigit()
                    .foregroundStyle(card.rank == 1 ? .white : Color(red: 0.07, green: 0.11, blue: 0.24))
                    .frame(width: 20, height: 20)
                    .background(card.rank == 1 ? Theme.accent : .white, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(card.rank == 1 ? 0.5 : 0)))
                    .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(name.isEmpty ? card.title : name)
                .font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.ink)
                .lineLimit(2).multilineTextAlignment(.leading)
                .frame(width: 186, alignment: .leading)
        }
        .contentShape(Rectangle())
        .task(id: card.session) {
            guard let path = card.session else { return }
            let found = await Task.detached(priority: .userInitiated) { () -> (URL?, URL?, String) in
                guard let session = StartVideos.session(at: path) else { return (nil, nil, path.lastPathComponent) }
                return (session, StartVideos.picture(of: session), Store.readMeta(session)?.title ?? session.lastPathComponent)
            }.value
            if !Task.isCancelled { session = found.0; video = found.1; name = found.2 }
        }
    }
}

@MainActor @Observable private final class StartScroll {
    var position = ScrollPosition(edge: .bottom)
    var prepending = false
    private weak var current: ClaudeChat?

    func open(_ chat: ClaudeChat) {
        guard current !== chat else { return }
        current = chat
        prepending = false
        position.scrollTo(edge: .bottom)
    }
}

/// Only the conversation scrolls. A short chat starts at the top, a long one follows the reply.
struct StartThreadRoom<Content: View>: View {
    var room: CGFloat? = nil
    var sent = 0
    @ViewBuilder var content: () -> Content
    @State private var atEnd = true
    @State private var scroll = StartScroll()

    var body: some View {
        @Bindable var scroll = scroll
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    content().environment(scroll)
                    Color.clear.frame(height: 1).id("latest")
                }.frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(atEnd ? .bottom : .top, for: .sizeChanges)
            .scrollPosition($scroll.position)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                atEnd = new.visibleRect.maxY >= new.contentSize.height - 4
                // Keep the same line under the pointer when rows appear above it.
                let added = new.contentSize.height - old.contentSize.height
                if scroll.prepending, added > 0 {
                    scroll.prepending = false
                    scroll.position.scrollTo(y: old.contentOffset.y + added)
                }
            }
            .onChange(of: sent) { _, _ in reader.scrollTo("latest", anchor: .bottom) }
            .overlay(alignment: .bottom) {
                if !atEnd {
                    Button { withAnimation(Theme.motion) { reader.scrollTo("latest", anchor: .bottom) } } label: {
                        Image(systemName: "arrow.down").frame(width: 32, height: 32)
                            .background(Theme.paper, in: Circle()).overlay(Circle().strokeBorder(Theme.border))
                    }.buttonStyle(PressStyle()).help("Jump to latest")
                }
            }
        }
        .frame(maxHeight: room ?? .infinity)
    }
}
