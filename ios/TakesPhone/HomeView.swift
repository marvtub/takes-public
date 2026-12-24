import PhotosUI
import SwiftUI

// Home on the phone (2026-12-22), as the Mac's start screen (StartPanel in Views.swift): say what
// you want, and Takes works out if it is work on a video, a new video or a question. The Mac does
// the working out (PhoneHome.swift there), so both follow the same rules. The question's thread is
// its own page. Under it stays the list of videos (SessionsView). Public.

/// What the Mac sends for Home (PhoneHomeInfo there).
struct HomeInfo: Codable, Hashable {
    struct Video: Codable, Hashable, Identifiable {
        var session: String
        var title: String
        var status: String
        var picture: String?
        var id: String { session }
    }
    struct Example: Codable, Hashable {
        var label: String
        var words: String
        var session: String?
    }
    var videos: [Video]
    var examples: [Example]
    /// The question of the thread that is still open.
    var asked: String?
    var camp: HomeCamp?
}

struct HomeCamp: Codable, Hashable {
    var goal: Int
    var count: Int
    var progress: String
    var dates: String
    var won: Bool
    var ended: Bool
    var undo: Bool
}

struct HomeReplyInfo: Decodable {
    struct Option: Decodable, Hashable { var session: String; var label: String }
    var stage: String
    var question: String?
    var options: [Option]?
    var session: Session?
    var tab: String?
    var error: String?
}

/// Home's words, its thread and what the Mac said. Its own object: typing here redraws the field,
/// not the list of videos.
@MainActor final class HomeFlow: ObservableObject {
    static let chatID = "board:start"

    enum Stage: Equatable {
        case idle
        /// The Mac reads the message.
        case reading
        case asking(String, [HomeReplyInfo.Option])
        case answering
    }

    @Published var info: HomeInfo?
    @Published var stage = Stage.idle
    /// Your message, until its copy comes back in the chat.
    @Published var asked = ""
    /// Why the last message did not go. The words are back in the box.
    @Published var failed: String?
    /// What to put back into the box after a message that did not go.
    @Published var back: String?
    private var turn = 0

    init() { info = Cache.load(HomeInfo.self, "home") }

    func load(_ model: Model) async {
        guard let data = try? await model.act("/api/home", [:], nil, method: "GET"),
              let fresh = try? API.decoder.decode(HomeInfo.self, from: data) else { return }
        if fresh != info {
            info = fresh
            Task.detached { Cache.save(fresh, "home") }
        }
    }

    /// Sends the words. The session to open, when a video took them.
    func send(_ text: String, _ model: Model) async -> HomeReplyInfo? {
        turn += 1
        let now = turn
        let before = stage
        asked = text
        failed = nil
        stage = .reading
        let tags = HomeTags.used(text, titles: (info?.videos ?? []).map { ($0.session, $0.title) })
        let r = await post(["text": text, "tags": tags.joined(separator: "\n")], model)
        // You started over or left while the Mac read it.
        guard now == turn else { return nil }
        return settle(r, text: text, before: before)
    }

    func pick(_ o: HomeReplyInfo.Option, _ model: Model) async -> HomeReplyInfo? {
        guard case .asking = stage else { return nil }
        turn += 1
        let now = turn
        let before = stage
        stage = .reading
        let r = await post(["action": "pick", "session": o.session], model)
        guard now == turn else { return nil }
        return settle(r, text: nil, before: before)
    }

    /// Back to an empty field. The Mac stops an answer that still runs.
    func over(_ model: Model) {
        turn += 1
        stage = .idle
        asked = ""
        failed = nil
        info?.asked = nil
        if model.chatID == Self.chatID { model.chatID = nil }
        Task { _ = await model.tryAct("/api/home", [:], ["action": "over"]) }
    }

    private func settle(_ r: Result<HomeReplyInfo, APIError>, text: String?, before: Stage) -> HomeReplyInfo? {
        switch r {
        case .success(let a):
            switch a.stage {
            case "answering": stage = .answering
            case "asking": stage = .asking(a.question ?? "Which video?", a.options ?? [])
            case "opened":
                stage = .idle
                asked = ""
                return a
            default: fall(a.error ?? "Takes could not do that. Try again.", text, before)
            }
        case .failure(let e):
            fall(e.status == 404 ? "Update Takes on your Mac to ask from here." : e.localizedDescription, text, before)
        }
        return nil
    }

    private func fall(_ why: String, _ text: String?, _ before: Stage) {
        failed = why
        back = text
        // Its words are in the box again, not also in a bubble.
        if text != nil { asked = "" }
        stage = before == .reading ? .idle : before
    }

    private func post(_ body: [String: String], _ model: Model) async -> Result<HomeReplyInfo, APIError> {
        do {
            // Reading a message can take the small agent up to 25 s.
            return .success(try API.decoder.decode(HomeReplyInfo.self, from: try await model.act("/api/home", [:], body, wait: 45)))
        } catch let e as APIError { return .failure(e) } catch {
            return .failure(APIError(status: 0, message: "The Mac's answer could not be read. Update Takes on both."))
        }
    }

    func camp(_ action: String, _ model: Model) async {
        if let e = await model.tryAct("/api/camp", [:], ["action": action]) { failed = e }
        await load(model)
    }
}

// MARK: - Hero

/// Nimo and the question, small: the videos keep the screen.
struct HomeHero: View {
    let camp: HomeCamp?
    let act: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image("Mascot").resizable().scaledToFit().frame(width: 58, height: 58)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What’s on your mind?").font(.nunito(size: 25, relativeTo: .title2)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Ask a question or tell me what you want to make.")
                        .font(.inter(.footnote)).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if let camp { CampCard(camp: camp, act: act) }
        }
    }
}

/// The posting goal of the Mac's Basecamp, with its check-in.
struct CampCard: View {
    let camp: HomeCamp
    let act: (String) -> Void
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: camp.won ? "flag.checkered" : "mountain.2.fill")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(camp.won ? Palette.live : Palette.accent)
                Text(camp.won ? "Goal reached" : camp.progress).font(.inter(.callout, .semibold)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                Text(camp.dates).font(.inter(.footnote)).monospacedDigit().foregroundStyle(Palette.muted)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.well)
                    Capsule().fill(camp.won ? Palette.live : Palette.accent)
                        .frame(width: camp.count == 0 ? 0 : max(6, g.size.width * CGFloat(min(camp.count, camp.goal)) / CGFloat(max(1, camp.goal))))
                }
            }
            .frame(height: 6)
            .animation(Brand.spring, value: camp.count)
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                if camp.ended {
                    Button("Done") { run("done") }.buttonStyle(.pill(.soft, small: true))
                } else {
                    Button { run("log") } label: { Label("I posted", systemImage: "checkmark") }
                        .buttonStyle(.pill(.soft, small: true))
                }
                if camp.undo {
                    Button("Undo") { run("undo") }.buttonStyle(.pill(.quiet, small: true))
                }
            }
            .disabled(busy)
        }
        .padding(14)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
        .onChange(of: camp) { _, _ in busy = false }
        .accessibilityIdentifier("home-camp")
    }

    private func run(_ action: String) {
        busy = true
        act(action)
        // An answer that changes nothing must not leave the buttons off.
        Task { try? await Task.sleep(for: .seconds(3)); busy = false }
    }
}

/// The videos you were in last, as pictures. A tap opens one.
struct HomeContinue: View {
    @EnvironmentObject var model: Model
    let videos: [HomeInfo.Video]
    let open: (HomeInfo.Video) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Continue").font(.inter(.subheadline, .semibold)).foregroundStyle(Palette.muted).padding(.horizontal, 22)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(videos) { v in card(v) }
                }
                .padding(.horizontal, 22)
            }
            .frame(height: 146)
            .scrollClipDisabled()
        }
        .accessibilityIdentifier("home-continue")
    }

    private func card(_ v: HomeInfo.Video) -> some View {
        Button { Brand.select(); open(v) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    if let p = v.picture {
                        RemoteImage(url: model.api.thumb(p, width: 480), maxPixels: 480) { $0.resizable().scaledToFill() } placeholder: { Palette.well }
                    } else {
                        Palette.accentSoft
                        Image(systemName: "text.alignleft").font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.accentInk)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Text(v.status).font(.inter(.caption, .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(7)
                }
                .frame(width: 176, height: 99)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
                Text(v.title).font(.inter(.footnote, .medium)).foregroundStyle(Palette.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .frame(width: 176, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressable(scale: 0.98))
        .accessibilityLabel("Continue \(v.title), \(v.status)")
    }
}

// MARK: - The field

/// The field of Home and of its thread: words or voice, "@" for a video, examples while it is empty.
struct HomeField: View {
    @EnvironmentObject var model: Model
    @ObservedObject var flow: HomeFlow
    var placeholder = "Ask, or say what to make"
    /// Examples show over the empty field: only on Home itself.
    var examples = false
    /// The answer still comes in: the arrow becomes Stop.
    var running = false
    var stop: () -> Void = {}
    /// The admin idea bar can take the field's place (SessionsView).
    var idea: (() -> Void)?
    let send: (String) -> Void
    @State private var draft = ""
    @State private var voice = VoiceNote()
    @FocusState private var typing: Bool

    private var hasText: Bool { draft.contains { !$0.isWhitespace } }
    private var videos: [HomeInfo.Video] { flow.info?.videos ?? [] }

    private var tags: [HomeInfo.Video] {
        guard typing, let q = ChatView.atQuery(draft, picked: videos.map(\.title)) else { return [] }
        let low = q.trimmingCharacters(in: .whitespaces).lowercased()
        return Array(videos.filter { low.isEmpty || $0.title.lowercased().contains(low) }.prefix(5))
    }

    var body: some View {
        let tags = tags
        VStack(alignment: .leading, spacing: 8) {
            if let why = flow.failed {
                Label { Text(why).foregroundStyle(Palette.ink) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.warn) }
                    .font(.inter(.footnote, .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).contentShape(Rectangle())
                    .onTapGesture { flow.failed = nil }
                    .accessibilityIdentifier("home-failed")
            }
            if !tags.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(tags) { v in PanelRow(icon: "film", title: v.title, detail: v.status) { tag(v) } }
                }
                .padding(6)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
                .transition(.opacity.combined(with: .offset(y: 6)))
            } else if examples, typing || videos.isEmpty, draft.isEmpty, !voice.recording, let list = flow.info?.examples, !list.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(list, id: \.label) { e in
                            Button { use(e) } label: { Text(e.label) }.buttonStyle(HomeChip())
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
            VoiceWords(voice: voice)
            HStack(alignment: .bottom, spacing: 6) {
                if let idea, !voice.recording, !hasText {
                    Button { Brand.select(); idea() } label: {
                        Image(systemName: "lightbulb").font(.system(size: 16, weight: .medium)).foregroundStyle(Palette.muted)
                            .frame(width: 34, height: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel("Jot an idea")
                }
                Group {
                    if voice.recording {
                        HStack(spacing: 8) {
                            Button { voice.cancel() } label: {
                                Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.muted)
                                    .frame(width: 32, height: 40).contentShape(Rectangle())
                            }
                            .accessibilityLabel("Discard recording")
                            VoiceBars(levels: voice.levels).foregroundStyle(Palette.ink)
                            Spacer(minLength: 0)
                        }
                    } else {
                        TextField(placeholder, text: $draft, axis: .vertical)
                            .font(.inter(.body)).foregroundStyle(Palette.ink)
                            .lineLimit(1...6).focused($typing)
                            .padding(.vertical, 9)
                            .accessibilityIdentifier("home-field")
                    }
                }
                .padding(.leading, idea == nil || voice.recording || hasText ? 14 : 0)
                button
            }
            .padding(5)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 25, style: .continuous)
                .strokeBorder(typing ? Palette.accent.opacity(0.5) : Palette.border, lineWidth: typing ? 1.5 : 1))
            .shadow(color: Palette.shadow, radius: 14, y: 5)
        }
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
        .animation(Brand.quick, value: typing)
        .animation(Brand.quick, value: hasText)
        .animation(Brand.quick, value: tags)
        .animation(Brand.quick, value: flow.failed)
        .onChange(of: flow.back) { _, words in
            guard let words else { return }
            if draft.isEmpty { draft = words }
            flow.back = nil
        }
        .onDisappear { voice.cancel() }
        .keepsDraft($draft, key: "homeDraft")
    }

    @ViewBuilder private var button: some View {
        if running && !hasText && !voice.recording {
            Button(action: stop) { icon("stop.fill", on: true, tint: Palette.ink) }
                .buttonStyle(.press).accessibilityLabel("Stop the reply")
        } else {
            let on = hasText || voice.recording
            Button { if on { go() } else { Task { await toggleVoice() } } } label: { icon(on ? "arrow.up" : "mic", on: on, tint: Palette.accent) }
                .buttonStyle(.press)
                .disabled(flow.stage == .reading || (running && on))
                .accessibilityLabel(on ? "Send to Takes" : "Record a voice message")
        }
    }

    private func icon(_ name: String, on: Bool, tint: Color) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .bold))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(on ? (tint == Palette.ink ? Palette.paper : .white) : Palette.accentInk)
            .frame(width: 40, height: 40)
            .background(on ? tint : Palette.accentSoft, in: Circle())
    }

    private func tag(_ v: HomeInfo.Video) {
        Brand.select()
        guard let at = draft.lastIndex(of: "@") else { return }
        draft.replaceSubrange(at..., with: "@" + v.title + " ")
    }

    /// An example's words and its video go into the field. You finish the line and send it.
    private func use(_ e: HomeInfo.Example) {
        Brand.select()
        let title = e.session.flatMap { id in videos.first { $0.session == id }?.title }
        draft = e.words + (title.map { "@" + $0 + " " } ?? "")
        typing = true
    }

    private func toggleVoice() async {
        guard voice.recording else {
            typing = false
            await voice.start()
            if let e = voice.error { flow.failed = e }
            return
        }
        let said = await voice.stop()
        guard !said.isEmpty else { return }
        let have = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = have.isEmpty ? said : have + " " + said
    }

    private func go() {
        Task {
            if voice.recording { await toggleVoice() }
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            guard model.connected else {
                flow.failed = "Your Mac is away. Your words stay here until it answers."
                return
            }
            draft = ""
            typing = false
            send(text)
        }
    }
}

/// A next step or an example: a quiet capsule.
struct HomeChip: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.inter(.subheadline, .medium)).foregroundStyle(Palette.ink).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 38)
            .background(Palette.paper, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in if down { Brand.tap() } }
            .contentShape(Capsule())
    }
}

// MARK: - The thread

/// A question's thread: your words, which video when Takes asks, and the answer with its cards and
/// next steps. A message that turns into work leaves here for that video.
struct HomeThread: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var live: LiveChat
    @ObservedObject var flow: HomeFlow
    let say: (String) -> Void
    let pick: (HomeReplyInfo.Option) -> Void
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var latest = 0
    @State private var shown = 20

    private var chat: Chat? { live.id == HomeFlow.chatID ? live.chat : nil }
    private var running: Bool { flow.stage == .answering && chat?.running == true }
    /// Only the conversation, as the Mac's Home: what Takes does shows in the working line.
    private var said: [Message] { (chat?.messages ?? []).filter { $0.role != .tool } }

    var body: some View {
        // A first question has nothing before it: the last thread's messages stay out until the Mac clears them.
        let said = flow.stage == .answering || inThread ? said : []
        let rows = Array(said.suffix(shown))
        VStack(spacing: 0) {
            TopBar(title: "Takes") {
                Button { Brand.select(); flow.over(model); dismiss() } label: {
                    RoundIcon(icon: "square.and.pencil", size: 44, label: "New question")
                }
                .buttonStyle(.press)
            }
            ChatTranscript(latestRequest: latest) {
                if rows.count < said.count {
                    Button("Show earlier messages") { shown += 20 }.buttonStyle(HomeChip()).frame(maxWidth: .infinity)
                }
                ForEach(rows) { m in
                    switch m.role {
                    case .user, .error: Bubble(message: m, files: [], show: { _ in })
                    default: HomeReply(text: m.text, live: !running && m.id == said.last?.id, open: open, follow: { latest += 1; say($0) })
                    }
                }
                // Your words show at once: the Mac's copy comes with the answer.
                if !flow.asked.isEmpty, said.last(where: { $0.role == .user })?.text != flow.asked {
                    Bubble(message: Message(id: Self.pending, role: .user, text: flow.asked, done: true), files: [], show: { _ in })
                }
                switch flow.stage {
                case .reading: working("Reading your message")
                case .asking(let q, let options): question(q, options)
                case .answering where running || said.last?.role == .user || said.isEmpty: working(line)
                default: EmptyView()
                }
            }
            .overlay {
                if flow.failed != nil, flow.asked.isEmpty, !inThread {
                    MascotEmpty(title: "That did not go through", message: "Your words are in the box below.", mood: .sorry)
                }
            }
            HomeField(flow: flow, placeholder: placeholder, running: running,
                      stop: { Task { _ = try? await model.api.stop(HomeFlow.chatID) } }) { latest += 1; say($0) }
        }
        .background(Palette.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task(id: flow.stage == .answering) {
            guard flow.stage == .answering, let c = try? await model.api.chat(HomeFlow.chatID) else { return }
            model.open(HomeFlow.chatID, chat: c)
        }
        .onDisappear { if model.chatID == HomeFlow.chatID { model.chatID = nil } }
    }

    private static let pending = UUID(uuidString: "00000000-0000-0000-0000-00000000A5ED")!

    /// A follow-up: the conversation so far stays on screen while the Mac reads the next message.
    private var inThread: Bool { flow.info?.asked != nil || (chat?.messages.isEmpty == false && flow.stage != .idle) }

    private var placeholder: String {
        if case .asking = flow.stage { return "Or say which one" }
        return running ? "Takes is replying" : "Ask a follow-up"
    }

    /// What Takes does now: its step, or that it thinks or writes.
    private var line: String {
        guard let chat, let last = chat.messages.last else { return "Thinking" }
        return chat.workingLine ?? ChatItem.words(last)
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 8) { WorkingDots(); Text(text).contentTransition(.opacity) }
            .font(.inter(.footnote, .medium)).foregroundStyle(Palette.accentInk)
            .animation(Brand.quick, value: text)
            .accessibilityElement(children: .combine)
    }

    private func question(_ q: String, _ options: [HomeReplyInfo.Option]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(q).font(.inter(.body)).foregroundStyle(Palette.ink)
            ForEach(options, id: \.session) { o in
                Button { Brand.select(); pick(o) } label: {
                    HStack(spacing: 10) {
                        Text(o.label).font(.inter(.callout, .medium)).foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 48)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.border))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.press)
                .accessibilityIdentifier("home-option")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One answer: the words, then a picture card for each video or post it ranks, then the next steps.
struct HomeReply: View {
    @EnvironmentObject var model: Model
    let text: String
    /// The newest answer, all there: its next steps can be tapped.
    var live = true
    let open: (String) -> Void
    let follow: (String) -> Void

    var body: some View {
        let a = HomeAnswer(text)
        VStack(alignment: .leading, spacing: 14) {
            if !a.words.isEmpty { ReplyView(text: a.words, files: [], show: { _ in }) }
            if !a.cards.isEmpty {
                let ids = model.sessions.map(\.id)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(a.cards, id: \.rank) { c in
                            let s = c.path.flatMap { HomeAnswer.session(of: $0, in: ids) }.flatMap { id in model.sessions.first { $0.id == id } }
                            HomeCard(card: c, session: s, ranked: a.cards.count > 1) { if let s { open(s.id) } }
                        }
                    }
                }
                .scrollClipDisabled()
            }
            if live, !a.next.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(a.next, id: \.self) { step in Button(step) { follow(step) }.buttonStyle(HomeChip()) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HomeCard: View {
    @EnvironmentObject var model: Model
    let card: HomeAnswer.Card
    let session: Session?
    let ranked: Bool
    let open: () -> Void

    var body: some View {
        let p = card.parts
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .bottomLeading) {
                    if let picture = session?.preview {
                        RemoteImage(url: model.api.thumb(picture, width: 480), maxPixels: 480) { $0.resizable().scaledToFill() } placeholder: { Palette.well }
                        LinearGradient(colors: [.clear, .black.opacity(0.66)], startPoint: .center, endPoint: .bottom)
                    } else {
                        LinearGradient(colors: [Palette.accent, Palette.accentInk], startPoint: .top, endPoint: .bottom)
                    }
                    (Text(p.number).font(.nunito(size: 19, heavy: true)) + Text(p.number.isEmpty ? p.unit : " " + p.unit).font(.inter(.footnote, .medium)))
                        .foregroundStyle(.white).monospacedDigit().lineLimit(1)
                        .padding(.horizontal, 10).padding(.bottom, 8)
                }
                .frame(width: 204, height: 115)
                .overlay(alignment: .topLeading) {
                    if ranked {
                        Text("\(card.rank)").font(.inter(.footnote, .bold)).monospacedDigit()
                            .foregroundStyle(card.rank == 1 ? .white : Color(red: 0.07, green: 0.11, blue: 0.24))
                            .frame(width: 24, height: 24).background(card.rank == 1 ? Palette.accent : .white, in: Circle())
                            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(session?.title ?? (card.title.isEmpty ? "Not in your library any more" : card.title))
                    .font(.inter(.footnote, .medium)).foregroundStyle(Palette.ink)
                    .lineLimit(2).multilineTextAlignment(.leading).frame(width: 204, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressable(scale: 0.98)).disabled(session == nil)
        .accessibilityIdentifier("home-card")
    }
}
