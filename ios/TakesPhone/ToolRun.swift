import SwiftUI

/// What the chat draws: a message, or a run of tool calls in a row. A run folds to one line from its
/// first step, as on the Mac (ChatItem in Chat.swift). A job that ended is a line of its own.
enum ChatItem: Identifiable, Hashable {
    case message(Message)
    case tools([Message])

    var id: UUID {
        switch self {
        case .message(let m): return m.id
        case .tools(let t): return t[0].id
        }
    }

    static let foldAt = 1

    static func group(_ messages: [Message]) -> [ChatItem] {
        var items: [ChatItem] = []
        var run: [Message] = []
        func flush() {
            if run.count >= foldAt { items.append(.tools(run)) } else { items += run.map(ChatItem.message) }
            run = []
        }
        for m in messages {
            if m.role == .tool && !m.isNote { run.append(m) } else { flush(); items.append(.message(m)) }
        }
        flush()
        return items
    }

    /// One step in plain words (StepWords, the Mac's own): "Reading hook.md", then "Read hook.md".
    static func words(_ m: Message) -> String {
        if m.isNote { return m.text }
        let (tool, detail) = StepWords.split(m.text)
        let w = StepWords.words(tool, details: detail.map { [$0] } ?? [], count: 1)
        return m.failed == true ? "\(w.run) did not work" : m.done ? w.done : w.run
    }

    /// One line for a finished run: the step itself, or "6 steps".
    static func summary(_ tools: [Message]) -> String {
        // The newest that worked: one dead end on the way is not what the run did.
        guard tools.count > 1, let last = tools.last(where: { $0.failed != true }) ?? tools.last else { return tools.first.map(words) ?? "" }
        return "\(tools.count) steps · \(words(last))"
    }
}

/// The messages of a chat with tool runs folded. The session chat and the Copilot chat use it.
/// Only the newest `page` items are drawn: the chat is a plain stack (2026-10-06), so a long
/// history cost layout on every open and every streamed word. Older ones come a page at a time,
/// and the chat stays on the message you read (2026-10-08).
struct ChatItems: View, Equatable {
    let messages: [Message]
    let running: Bool
    /// What else the bubbles draw from: the session's files, and the messages that wait on the phone.
    var files: [RemoteFile] = []
    var waiting: Set<UUID> = []
    let bubble: (Message) -> Bubble
    /// The first page fills the screen a few times over; laying out 80 made a long chat slow to open (2026-12-22).
    static let first = 30
    static let page = 80
    @State private var shown = Self.first

    /// Nothing new to draw: typing in the box, or an upload's progress, must not go through the whole chat.
    nonisolated static func == (a: ChatItems, b: ChatItems) -> Bool {
        a.running == b.running && a.messages == b.messages && a.files == b.files && a.waiting == b.waiting
    }

    var body: some View {
        let all = ChatItem.group(messages)
        let items = all.count > shown ? Array(all.suffix(shown)) : all
        ScrollViewReader { proxy in
            if items.count < all.count {
                Button {
                    shown += Self.page
                } label: {
                    Text("Show earlier messages").font(.inter(.footnote, .medium)).foregroundStyle(Palette.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.press)
            }
            ForEach(items) { item in
                switch item {
                case .message(let m): bubble(m).equatable().id(m.id)
                    case .tools(let t): ToolRun(tools: t, active: running && item.id == items.last?.id).id(item.id)
                }
            }
            .onChange(of: shown) { oldShown, _ in
                let previous = all.count > oldShown ? Array(all.suffix(oldShown)) : all
                guard let top = previous.first?.id else { return }
                // Keep the old first message on top after the new page joins the layout.
                DispatchQueue.main.async { proxy.scrollTo(top, anchor: .top) }
            }
        }
    }
}

/// One step: a turning ring while it runs, then a tick, or a cross when it did not work.
struct ToolLine: View {
    let message: Message

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if !message.done {
                    ToolSpinner().transition(.opacity)
                } else {
                    Image(systemName: message.failed == true ? "xmark" : "checkmark").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(message.failed == true ? Palette.warn : Palette.faint)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 16, height: 16)
            Text(ChatItem.words(message)).lineLimit(message.isNote ? 3 : 1).truncationMode(.tail)
                .foregroundStyle(message.done ? Palette.muted : Palette.ink)
                .contentTransition(.opacity)
        }
        .font(.inter(.footnote, message.done ? .regular : .medium))
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Brand.quick, value: message.done)
        .accessibilityElement(children: .combine)
    }
}

/// The steps between two messages. While they run, the newest shows under a count of the earlier
/// ones; once done, one line. A tap opens the full list.
struct ToolRun: View {
    let tools: [Message]
    /// The run Takes is still adding to.
    let active: Bool
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !(running && tools.count == 1) {
                Button { withAnimation(Brand.quick) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.faint)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 16, height: 16)
                        Text(label).lineLimit(1).truncationMode(.tail)
                    }
                    .font(.inter(.footnote)).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.press)
                .accessibilityLabel(open ? "Hide the steps" : "Show every step")
                .accessibilityValue(label)
            }
            if open {
                ForEach(tools) { ToolLine(message: $0) }
            } else if running, let last = tools.last {
                ToolLine(message: last).id(last.id).transition(.opacity)
            }
        }
        .animation(Brand.quick, value: tools.count)
    }

    private var running: Bool { active || tools.contains { !$0.done } }

    private var label: String {
        if open { return tools.count == 1 ? "1 step" : "\(tools.count) steps" }
        guard running else { return ChatItem.summary(tools) }
        return tools.count == 2 ? "1 earlier step" : "\(tools.count - 1) earlier steps"
    }
}

/// A thin ring that turns, as on the Mac. Driven by the clock (see WorkingDots for why).
struct ToolSpinner: View {
    var color = Palette.accent
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { context in
            let t = still ? 0 : context.date.timeIntervalSinceReferenceDate
            Circle().trim(from: 0, to: 0.7)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 11, height: 11)
                .rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360))
        }
    }
}

/// "Thinking" under a chat while Takes works, unless its running step says more.
struct WorkingLine: View {
    let chat: Chat

    var body: some View {
        if let line = chat.workingLine {
            HStack(spacing: 8) { WorkingDots(); Text(line).contentTransition(.opacity) }
                .font(.inter(.footnote, .medium)).foregroundStyle(Palette.accentInk)
                .animation(Brand.quick, value: line)
                .accessibilityElement(children: .combine)
        }
    }
}
