import AppKit
import SwiftUI

/// A chat source belongs to one mounted panel, even when the same chat is open elsewhere.
@MainActor struct ChatSectionScope {
    let owner: UUID
    let target: ChatTarget
    let snapshot: (String) -> [String: Any]?
    let part: (String, String?, @escaping @MainActor () -> Bool) -> AnyView?
    let picture: () -> ChatReading
}

struct ChatReading: Codable, Equatable, Sendable {
    struct QueueRow: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let text: String
    }

    var session: String?
    var board: String?
    var title: String
    var agent: String
    var context: Double?
    var docked: Bool
    var running: Bool
    var focused: Bool
    var placeholder: String
    var draft: String
    var attachmentNames: [String]
    var messages: [ChatMessage]
    var jobs: [Job]
    var commands: [AgentCommand]
    var pid: pid_t?
    var queue: [QueueRow]
    var width: CGFloat
    var height: CGFloat
    var offset: CGFloat
    var now: Date
}

@MainActor
@Observable final class ChatViewportReading {
    var size = CGSize(width: 390, height: 560)
    @ObservationIgnored var offset: CGFloat = 0
    var atEnd = true

    struct Position: Equatable {
        let offset: CGFloat
        let atEnd: Bool
    }
}

extension ChatMessage {
    var sectionRow: [String: Any] {
        ["role": role.rawValue, "text": ChatSections.sampleText(text, bytes: 3072), "done": done]
    }
}

extension Job {
    var chatSample: [String: Any] {
        ["id": id, "label": ChatSections.sampleText(label), "status": status.rawValue, "progress": progress ?? NSNull(),
         "stage": stage.map { ChatSections.sampleText($0) } ?? NSNull(), "error": error.map { ChatSections.sampleText($0) } ?? NSNull()]
    }

    func sameRun(as job: Job) -> Bool {
        folder.standardizedFileURL == job.folder.standardizedFileURL && id == job.id
            && started == job.started && pid == job.pid
    }
}

extension AgentCommand {
    var chatSample: [String: Any] {
        ["id": id, "command": ChatSections.sampleText(command, bytes: 2048), "seconds": seconds, "port": port ?? NSNull()]
    }
}

@MainActor
@Observable final class ChatCommandRows {
    private(set) var rows: [AgentCommand] = []
    private(set) var hasRows = false
    private(set) var sectionRows: [AgentCommand] = []
    @ObservationIgnored private var watching: ClaudeChat.AgentRun?
    @ObservationIgnored private var pollID = UUID()

    func close() {
        pollID = UUID()
        watching = nil
        set([])
    }

    func poll(_ run: ClaudeChat.AgentRun?, currentRun: @escaping @MainActor () -> ClaudeChat.AgentRun?,
              list: @escaping @Sendable (pid_t) -> [AgentCommand] = { AgentCommands.list(under: $0) }) async {
        close()
        guard let run else { return }
        watching = run
        let id = pollID
        defer { if pollID == id { close() } }
        while !Task.isCancelled {
            let rows = await Task.detached(priority: .utility) { list(run.pid) }.value
            guard !Task.isCancelled, pollID == id, currentRun() == run else { return }
            set(rows)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    @discardableResult
    func act(_ command: AgentCommand, currentRun: @escaping @MainActor () -> ClaudeChat.AgentRun?,
             valid: @escaping @MainActor () -> Bool, open url: URL? = nil,
             waitForEscalation: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(2)) })
        -> Task<Void, Never>? {
        guard current(command, run: currentRun()), valid() else { return nil }
        if let url {
            let id = pollID
            return Task {
                let matches = await Task.detached(priority: .utility) { AgentCommands.matches(command) }.value
                if matches, pollID == id, current(command, run: currentRun()), valid() { NSWorkspace.shared.open(url) }
            }
        }
        set(rows.filter { $0.id != command.id })
        // Stop belongs to the accepted action. Closing or docking the panel ends only its poll.
        return Task.detached(priority: .utility) {
            let targets = AgentCommands.targets(command)
            guard !targets.isEmpty, AgentCommands.matches(command) else { return }
            AgentCommands.signal(targets, SIGTERM)
            await waitForEscalation()
            AgentCommands.signal(targets, SIGKILL)
        }
    }

    private func current(_ command: AgentCommand, run: ClaudeChat.AgentRun?) -> Bool {
        run != nil && watching == run && rows.contains { $0.id == command.id && $0.port == command.port }
    }

    private func set(_ value: [AgentCommand]) {
        if rows != value { rows = value }
        let sameRows = sectionRows.count == value.count && zip(sectionRows, value).allSatisfy {
            $0.id == $1.id && $0.command == $1.command && $0.port == $1.port && $0.parent == $1.parent
        }
        if !sameRows { sectionRows = value }
        if hasRows != !value.isEmpty { hasRows = !value.isEmpty }
    }
}

/// The accessory list grows to its content until it needs a scroll of its own.
struct ChatAccessoryLane<Content: View>: View {
    let ids: [String]
    let region: String
    let height: CGFloat
    @ViewBuilder var content: (String, CGFloat?) -> Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        let spacing: CGFloat = region == "tray" ? DS.Space.s8 : 0
        let limit = ChatAccessoryLayout.movableLimit(height)
        if ChatSections.accessories.contains(where: ids.contains) {
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) { sections }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { _, height in
                contentHeight = height
            }
            .frame(height: min(contentHeight ?? limit, limit))
        } else {
            ChatAccessoryLayout(spacing: spacing, limit: limit) {
                ForEach(ids, id: \.self) { id in content(id, nil) }
            }
                .clipped().contentShape(Rectangle())
        }
    }

    private var sections: some View {
        ForEach(ids, id: \.self) { id in
            VStack(alignment: .leading, spacing: 0) { content(id, height) }
        }
    }
}

/// A decoration has its own height budget. The transcript and field stay outside its proposal.
struct ChatAccessoryLayout: Layout {
    // Two movable lanes and four placement lanes share at most two thirds of the panel.
    static func movableLimit(_ height: CGFloat) -> CGFloat { height / 4 }
    static func placementLimit(_ height: CGFloat) -> CGFloat { height / 24 }

    let spacing: CGFloat
    let limit: CGFloat
    var fillsWidth = false

    private func placed(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [(Int, CGSize, CGFloat)] {
        var y: CGFloat = 0
        var list: [(Int, CGSize, CGFloat)] = []
        for (index, view) in subviews.enumerated() {
            let next = y + (list.isEmpty ? 0 : spacing)
            let size = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: max(0, limit - next)))
            guard size.height > 0 || size.width > 0 else { continue }
            guard size.height.isFinite, size.width.isFinite, next + size.height <= limit,
                  size.width <= (proposal.width ?? .infinity) + 0.5 else { continue }
            list.append((index, size, next))
            y = next + size.height
        }
        return list
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let list = placed(proposal, subviews)
        let proposedWidth = fillsWidth ? proposal.width.flatMap { $0.isFinite ? $0 : nil } : nil
        let width = proposedWidth ?? list.map { $0.1.width }.max() ?? 0
        return CGSize(width: width, height: list.last.map { $0.2 + $0.1.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let visible = placed(proposal, subviews)
        for (index, view) in subviews.enumerated() {
            if !visible.contains(where: { $0.0 == index }) {
                view.place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .topLeading, proposal: .zero)
            }
        }
        for (index, size, y) in visible {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.minY + y),
                       proposal: ProposedViewSize(width: bounds.width, height: size.height))
        }
    }
}

/// A replacement may fit within the accessory budget. Its native fallback can use the whole scroll.
struct ChatAccessoryReplacement: Layout {
    let limit: CGFloat

    private func choice(width: CGFloat?, subviews: Subviews) -> (Int, CGSize) {
        let ideal = ProposedViewSize(width: width, height: nil)
        let custom = subviews[0].sizeThatFits(ideal)
        if custom.height <= limit && custom.width <= (width ?? .infinity) + 0.5 { return (0, custom) }
        return (1, subviews[1].sizeThatFits(ideal))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let (_, size) = choice(width: width, subviews: subviews)
        return CGSize(width: width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (index, size) = choice(width: bounds.width, subviews: subviews)
        subviews[index].place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: bounds.width, height: size.height))
        subviews[1 - index].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .topLeading, proposal: .zero)
    }
}

/// The native field's bounds identify its editor as soon as AppKit changes the responder.
struct ChatFieldFocus: NSViewRepresentable {
    @MainActor private static let markers = NSHashTable<Marker>.weakObjects()

    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { ChatFieldFocus.markers.add(self) }
            else { ChatFieldFocus.markers.remove(self) }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ marker: Marker, context: Context) {}

    @MainActor static func owns(_ responder: NSResponder?) -> Bool {
        guard let editor = responder as? NSTextView, editor.isEditable, let window = editor.window else { return false }
        // AppKit reuses the field editor when focus moves between text fields in a window.
        let field = (editor.delegate as? NSTextField).map { $0 as NSView } ?? editor
        let center = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        return markers.allObjects.contains {
            $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).contains(center)
        }
    }
}

extension View {
    func chatFieldChrome(focused: Bool, scale: CGFloat) -> some View {
        padding(.leading, DS.Space.s14).padding(.trailing, DS.Space.s6).padding(.vertical, DS.Space.s4)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: DS.Radius.r14))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.r14)
                .strokeBorder(focused ? Theme.muted.opacity(0.5) : Theme.border, lineWidth: 1 / scale))
    }
}

struct ChatSendGlyph: View {
    let enabled: Bool
    let stopping: Bool

    var body: some View {
        ZStack {
            Circle().fill(enabled ? Theme.ink : Theme.border)
            if stopping {
                RoundedRectangle(cornerRadius: DS.Radius.r3).fill(Theme.paper).frame(width: 9, height: 9)
            } else {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.paper)
            }
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
    }
}

private struct ChatFrozenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var chatFrozen: Bool {
        get { self[ChatFrozenKey.self] }
        set { self[ChatFrozenKey.self] = newValue }
    }
}
