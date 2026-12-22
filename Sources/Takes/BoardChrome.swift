import SwiftUI

/// The space between a board's sections as data (2026-11-15, design/mods-space-spec.md). A board
/// names its regions (one per group of BoardSections calls), the rules and the room for floating
/// parts that belong to a section, and its root. BoardSections draws that chrome, so a section a
/// plugin hides takes its rule and its room with it. Before, each parent view drew them by hand,
/// and a hidden section left a line and 72 pt behind.
///
/// Only a board with a picture (a scene) is in the table: the picture is what proves the table.
/// This file holds the public boards; a plugin brings its own boards' rows in its `chrome`.
enum BoardChrome {
    /// A line on one edge of a section.
    struct Rule: Equatable {
        var edge: Edge
        var opacity: Double = 1
        /// Drawn over the section's edge: it takes no room. The only kind allowed where the stack
        /// has spacing or is a ZStack, since a rule as one more child would get spacing too.
        var overlay = false
        /// Drawn only when one of these sections is not hidden either.
        var needs: [String] = []
    }

    /// Clear room on one edge of a section, for a part that floats there.
    struct Room: Equatable {
        var edge: Edge
        var size: CGFloat
        /// Padding on the section's own content, not a child of the stack (for a ZStack).
        var inset = false
        var needs: [String] = []
        /// A name in `conditions`.
        var whileTrue: String? = nil
    }

    struct Part: Equatable {
        var rules: [Rule] = []
        var room: [Room] = []
    }

    enum Kind: Equatable {
        case stack(Axis)
        /// A ZStack or a set of overlays: nothing pushes anything, so nothing is summed.
        case layered
        case overlay(StageLane)
    }

    /// The page padding a container may have, per side of the axis and across it.
    struct Insets: Equatable {
        var x: CGFloat = 0
        var y: CGFloat = 0
    }

    /// What one group of BoardSections calls draws into.
    struct Region {
        var kind: Kind = .stack(.vertical)
        var ids: [String]
        /// The spacings the Swift stack may use. A fact for the fill check, not an override.
        var spacing: [CGFloat] = [0]
        /// The padding inside the region's container (a BoardRegion), when it has one.
        var insets: [Insets] = [Insets()]
        /// The container scrolls: its sections may end before it does.
        var scrolls = false
        /// The one section that takes the room that is left.
        var fills: String? = nil
        /// Built only when one of these sections is not hidden.
        var needs: [String] = []
        /// How many BoardSections calls draw into it.
        var calls = 1
        var parts: [String: Part] = [:]
    }

    indirect enum Child {
        case region(String)
        /// A named child that is no section (`.boardChild(name)`).
        case view(String)
        /// A nested stack: two columns under a header.
        case group(Axis, [Child], spacing: [CGFloat] = [0])
    }

    struct Root {
        var axis: Axis = .vertical
        var children: [Child]
        var spacing: [CGFloat] = [0]
        var insets: [Insets] = [Insets()]
        /// The children sit in a frame that is larger than they are (a centred panel): the room
        /// before the first and after the last is not theirs to fill.
        var loose = false
    }

    struct Board {
        var root: Root
        var regions: [String: Region]
    }

    @MainActor private(set) static var boards: [String: Board] = Plugins.built.reduce(into: BoardChromeTable.shipped) { all, plugin in
        all.merge(plugin.chrome) { _, new in new }
    }

    /// More rows, for a test's own board. A plugin's boards come from its `chrome`.
    @MainActor static func register(_ more: [String: Board]) {
        boards.merge(more) { _, new in new }
    }

    @MainActor static let conditions: [String: @MainActor (AppModel?) -> Bool] = [
        "not_recording": { !($0?.isRecording ?? false) },
    ]


    /// The chrome that draws for one section now. A plain decision, so tests read it without a view.
    @MainActor static func drawn(_ part: Part, id: String, layout: BoardLayoutOverride?, app: AppModel?) -> Part {
        let hidden = layout?.hidden ?? []
        func met(_ needs: [String]) -> Bool { needs.isEmpty || needs.contains { !hidden.contains($0) } }
        let rules = layout?.rulesOff.contains(id) == true ? [] : part.rules.filter { met($0.needs) }
        let room = part.room.filter { r in
            met(r.needs) && (r.whileTrue.flatMap { conditions[$0] }?(app) ?? true)
        }
        return Part(rules: rules, room: room)
    }
}

/// Where a view asks what the plugins' layouts hide: `@Environment(\.boardLayouts)`. The app's
/// answer is the plugins'; a test or a picture hands in its own store's.
struct BoardLayouts {
    let of: @MainActor (String) -> BoardLayoutOverride?

    /// One of these sections is not hidden. For chrome that stays in Swift, beside views that
    /// are no section.
    @MainActor func draws(_ board: String, _ ids: [String]) -> Bool {
        let hidden = of(board)?.hidden ?? []
        return ids.contains { !hidden.contains($0) }
    }

    /// A region's container is built: one of its ids (or of `available`, where data decides) is
    /// not hidden, and one of its `needs`, when it has any.
    @MainActor func regionDraws(_ board: String, _ name: String, available: [String]?) -> Bool {
        let region = BoardChrome.boards[board]?.regions[name]
        let hidden = of(board)?.hidden ?? []
        let ids = available ?? region?.ids ?? []
        guard ids.contains(where: { !hidden.contains($0) }) || (available == nil && region == nil) else { return false }
        let needs = region?.needs ?? []
        return needs.isEmpty || needs.contains { !hidden.contains($0) }
    }
}

private struct BoardLayoutsKey: EnvironmentKey {
    static let defaultValue = BoardLayouts(of: { Plugins.layout($0) })
}

extension EnvironmentValues {
    var boardLayouts: BoardLayouts {
        get { self[BoardLayoutsKey.self] }
        set { self[BoardLayoutsKey.self] = newValue }
    }
}

/// What a plugin changes of a board's space.
struct BoardLayoutOverride: Equatable {
    /// Sections the layout leaves out.
    var hidden: Set<String> = []
    /// Sections whose rules are off.
    var rulesOff: Set<String> = []
    var order: [String]? = nil
    var regions: [String: [String]] = [:]
    var fills: [String: BoardRouting.Fill] = [:]
}

private struct BoardPlanKey: EnvironmentKey { static let defaultValue: BoardPlan? = nil }
extension EnvironmentValues {
    var boardPlan: BoardPlan? {
        get { self[BoardPlanKey.self] }
        set { self[BoardPlanKey.self] = newValue }
    }
}

// MARK: - Drawing

/// One section with its chrome, as siblings and with no wrapper: the board's own stack lays them
/// out as it laid out the hand-written `section; Rule()` before.
struct BoardChromeAround<Content: View>: View {
    let board: String
    let region: String?
    let id: String
    let layout: BoardLayoutOverride?
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        if let region, let part = BoardChrome.boards[board]?.regions[region]?.parts[id] {
            let d = BoardChrome.drawn(part, id: id, layout: layout, app: part.room.contains { $0.whileTrue != nil } ? app : nil)
            ForEach(Self.flow(d, [.top, .leading]), id: \.self) { piece(d, $0) }
            if d.rules.contains(where: \.overlay) || d.room.contains(where: \.inset) {
                content.modifier(BoardChromeInside(part: d, id: id))
            } else {
                content
            }
            ForEach(Self.flow(d, [.bottom, .trailing]), id: \.self) { piece(d, $0) }
        } else {
            content
        }
    }

    /// The in-flow pieces on these edges, in drawing order: "rule.0", "room.1".
    static func flow(_ d: BoardChrome.Part, _ edges: [Edge]) -> [String] {
        let before = edges.contains(.top)
        let rules = d.rules.indices.filter { !d.rules[$0].overlay && edges.contains(d.rules[$0].edge) }.map { "rule.\($0)" }
        let room = d.room.indices.filter { !d.room[$0].inset && edges.contains(d.room[$0].edge) }.map { "room.\($0)" }
        // Room is the outer piece: over a top rule, under a bottom one.
        return before ? room + rules : rules + room
    }

    @ViewBuilder private func piece(_ d: BoardChrome.Part, _ key: String) -> some View {
        let i = Int(key.split(separator: ".")[1]) ?? 0
        if key.hasPrefix("rule") {
            let r = d.rules[i]
            BoardRuleLine(rule: r).modifier(BoardMark(kind: "rule", id: id, edge: r.edge, board: board))
        } else {
            let r = d.room[i]
            let vertical = r.edge == .top || r.edge == .bottom
            Color.clear.frame(width: vertical ? nil : r.size, height: vertical ? r.size : nil)
                .modifier(BoardMark(kind: "room", id: id, edge: r.edge, board: board))
        }
    }
}

private struct BoardRuleLine: View {
    let rule: BoardChrome.Rule
    var body: some View {
        // The same views the boards drew by hand, so the pictures stay the same.
        let line = Rule(vertical: rule.edge == .leading || rule.edge == .trailing)
        if rule.opacity == 1 { line } else { line.opacity(rule.opacity) }
    }
}

/// Chrome that takes no room of its own: rules over an edge, room as padding.
private struct BoardChromeInside: ViewModifier {
    let part: BoardChrome.Part
    let id: String

    func body(content: Content) -> some View {
        var pad = EdgeInsets()
        for r in part.room where r.inset {
            switch r.edge {
            case .top: pad.top += r.size
            case .bottom: pad.bottom += r.size
            case .leading: pad.leading += r.size
            case .trailing: pad.trailing += r.size
            }
        }
        return content.padding(pad).overlay {
            ForEach(Array(part.rules.enumerated()).filter { $0.element.overlay }, id: \.offset) { _, r in
                BoardRuleLine(rule: r)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.alignment(r.edge))
            }
        }
    }

    static func alignment(_ e: Edge) -> Alignment {
        switch e {
        case .top: .top
        case .bottom: .bottom
        case .leading: .leading
        case .trailing: .trailing
        }
    }
}

/// A container that holds sections and nothing else. It is not built when a plugin's layout hides
/// every one of its sections, so an empty stack leaves no spacing behind. Never put it round a
/// branch with other views: they would go with it.
struct BoardRegion<Content: View>: View {
    let board: String
    let name: String
    /// Where data decides which sections there are now: nothing is built for an empty list.
    var available: [String]? = nil
    var resolved: Bool? = nil
    @ViewBuilder var content: Content
    @Environment(\.boardLayouts) private var layouts

    var body: some View {
        if resolved ?? layouts.regionDraws(board, name, available: available) {
            content
                .environment(\.boardRegion, BoardRegionName(board: board, name: name))
                .modifier(BoardMark(kind: "region", id: name, board: board))
        }
    }
}

extension View {
    /// A child of a board's root that is no section: the fill check counts its frame.
    func boardChild(_ name: String, board: String) -> some View {
        modifier(BoardMark(kind: "child", id: name, board: board))
    }
}

// MARK: - Pictures

struct BoardRegionName: Equatable {
    let board: String
    let name: String
}

/// What a board's picture collects while it draws.
@MainActor final class BoardShotSink {
    /// Section ids each board offered, in the order of the calls.
    var offered: [String: [String]] = [:]
    var frames: [BoardFrame] = []
    var plans: [String: BoardPlan] = [:]
    func offer(_ board: String, _ ids: [String]) {
        var all = offered[board] ?? []
        for id in ids where !all.contains(id) { all.append(id) }
        offered[board] = all
    }
}

/// Where one part of a board is in its picture, in points from the top left.
struct BoardFrame: Equatable, Codable, Sendable {
    /// "section", "rule", "room", "region", "child" or "mod".
    var kind: String
    var board: String
    var id: String
    var region: String?
    var edge: String?
    var x: Double, y: Double, w: Double, h: Double
    var owner: String? = nil
    var placement: String? = nil
    var key: String? = nil
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

struct BoardFrameMark {
    let kind: String
    let board: String
    let id: String
    let region: String?
    let edge: String?
    let owner: String?
    let placement: String?
    let key: String?
    let clipped: Bool
    let anchor: Anchor<CGRect>
}

struct BoardFramesKey: PreferenceKey {
    static let defaultValue: [BoardFrameMark] = []
    static func reduce(value: inout [BoardFrameMark], nextValue: () -> [BoardFrameMark]) { value += nextValue() }
}

private struct BoardShotKey: EnvironmentKey { static let defaultValue: BoardShotSink? = nil }
private struct BoardRegionKey: EnvironmentKey { static let defaultValue: BoardRegionName? = nil }

extension EnvironmentValues {
    /// Set while a board draws for its picture, offscreen: arrival motion shows at once, lazy
    /// stacks build every row, and each section says where it is.
    var boardShot: BoardShotSink? {
        get { self[BoardShotKey.self] }
        set { self[BoardShotKey.self] = newValue }
    }
    /// The region the sections inside draw into.
    var boardRegion: BoardRegionName? {
        get { self[BoardRegionKey.self] }
        set { self[BoardRegionKey.self] = newValue }
    }
}

/// Says where a view is, only while a picture is made. Otherwise the view is as it was.
struct BoardMark: ViewModifier {
    let kind: String
    let id: String
    var edge: Edge? = nil
    let board: String
    var owner: String? = nil
    var placement: String? = nil
    var key: String? = nil
    var clipped = false
    @Environment(\.boardShot) private var shot
    @Environment(\.boardRegion) private var region

    func body(content: Content) -> some View {
        if shot != nil {
            let b = board
            let r = kind == "region" || (kind == "child" && owner == nil) ? nil : (region?.board == b ? region?.name : nil)
            // Added to what the views inside said: a section can hold a whole board (Record's
            // script column), and a plain preference would replace theirs.
            content.transformAnchorPreference(key: BoardFramesKey.self, value: .bounds) {
                $0.append(BoardFrameMark(kind: kind, board: b, id: id, region: r, edge: edge.map(Self.word),
                                             owner: owner, placement: placement, key: key, clipped: clipped, anchor: $1))
            }
        } else {
            content
        }
    }

    static func word(_ e: Edge) -> String {
        switch e {
        case .top: "top"
        case .bottom: "bottom"
        case .leading: "leading"
        case .trailing: "trailing"
        }
    }
}

extension View {
    /// The root of a board's picture: it turns each mark into a frame. A section that draws
    /// several views gets one frame, the join of their rectangles.
    func boardFrames(into sink: BoardShotSink) -> some View {
        environment(\.boardShot, sink)
            .backgroundPreferenceValue(BoardFramesKey.self) { marks in
                GeometryReader { g in
                    let viewports = marks.filter { $0.kind == "part_viewport" }
                    let chatRegions = marks.reduce(into: [String: CGRect]()) { regions, mark in
                        guard mark.kind == "region", mark.board == "chat" else { return }
                        let rect = g[mark.anchor]
                        if !rect.isEmpty { regions[mark.id] = regions[mark.id].map { $0.union(rect) } ?? rect }
                    }
                    let viewport = CGRect(origin: .zero, size: g.size)
                    let _ = sink.frames = BoardFrame.joined(marks.compactMap { m in
                        guard m.kind != "part_viewport" else { return nil }
                        var r = g[m.anchor]
                        if m.kind == "part" {
                            r = r.intersection(viewport)
                            if m.clipped, let clip = viewports.first(where: { $0.board == m.board && $0.id == m.owner }) {
                                r = r.intersection(g[clip.anchor])
                            }
                            guard !r.isNull, !r.isEmpty else { return nil }
                        }
                        if m.board == "chat", let region = m.region,
                           let clip = chatRegions[region] {
                            r = r.intersection(clip)
                            guard !r.isNull, !r.isEmpty else { return nil }
                        }
                        return BoardFrame(kind: m.kind, board: m.board, id: m.id, region: m.region, edge: m.edge,
                                          x: r.minX, y: r.minY, w: r.width, h: r.height, owner: m.owner,
                                          placement: m.placement, key: m.key)
                    })
                    Color.clear
                }
            }
    }
}

extension BoardFrame {
    /// One frame per (kind, board, id, region, edge), in the order they first came, rounded to a
    /// hundredth so two passes of the same layout compare equal.
    static func joined(_ frames: [BoardFrame]) -> [BoardFrame] {
        var out: [BoardFrame] = []
        for f in frames {
            if let i = out.firstIndex(where: { $0.kind == f.kind && $0.board == f.board && $0.id == f.id && $0.region == f.region && $0.edge == f.edge
                                              && $0.owner == f.owner && $0.placement == f.placement && $0.key == f.key }) {
                let u = out[i].rect.union(f.rect)
                out[i].x = u.minX; out[i].y = u.minY; out[i].w = u.width; out[i].h = u.height
            } else {
                out.append(f)
            }
        }
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return out.map { f in
            var f = f
            f.x = r(f.x); f.y = r(f.y); f.w = r(f.w); f.h = r(f.h)
            return f
        }
    }
}

/// The chrome of the public boards. Each row is proved by that board's picture
/// (Tests/TakesTests/BoardChromeTests.swift and the private BoardSpaceTests).
enum BoardChromeTable {
    typealias B = BoardChrome
    /// The line under a heading.
    private static let below = B.Part(rules: [B.Rule(edge: .bottom)])
    @MainActor static let shipped: [String: BoardChrome.Board] = [
        "stage": B.Board(root: B.Root(children: [.view("stage.underlay")]), regions: [
            "camera": B.Region(kind: .layered, ids: ["stage.camera"]),
            "bottom": B.Region(kind: .overlay(.bottom), ids: ["stage.pill"]),
            "center": B.Region(kind: .overlay(.center), ids: ["stage.overlay"]),
            "top": B.Region(kind: .overlay(.top), ids: ["stage.notice"]),
        ]),
        // The Record tab's right column: the script grows, the takes sit under a rule, and 72 pt
        // under them stay clear for the chat button (not while a take records).
        "record": B.Board(
            root: B.Root(children: [.region("column")]),
            regions: ["column": B.Region(
                ids: ["record.script", "record.takes", "record.takes_empty"], fills: "record.script", calls: 2,
                parts: ["record.takes": B.Part(rules: [B.Rule(edge: .top, needs: ["record.script"])],
                                               room: [B.Room(edge: .bottom, size: 72, whileTrue: "not_recording")])])]),
        // The Post tab is layers: the page, the drawers over its right edge, the bar over its top.
        "post": B.Board(
            root: B.Root(children: [.region("main")], loose: true),
            regions: [
                "main": B.Region(kind: .layered, ids: ["post.empty", "post.feed"],
                                 parts: ["post.empty": B.Part(room: [B.Room(edge: .top, size: 56, inset: true, needs: PlatformPostPane.barIDs)])]),
                "side": B.Region(kind: .layered, ids: ["post.side"]),
                "bar": B.Region(kind: .stack(.horizontal), ids: ["post.switch", "post.variants", "post.slides"], spacing: [14]),
                "tools": B.Region(kind: .stack(.horizontal), ids: ["post.counter", "post.actions"], spacing: [14]),
            ]),
        // The chat panel: the transcript takes the room between the head and the box.
        "chat": B.Board(
            root: B.Root(children: [.region("header"), .region("viewport"), .region("composer")], loose: true),
            regions: [
                "header": B.Region(ids: ChatSections.movable, scrolls: true, parts: ["chat.header": below]),
                "viewport": B.Region(ids: ["chat.transcript"], fills: "chat.transcript"),
                "messages": B.Region(ids: ["chat.empty", "chat.rows"], spacing: [10], insets: [.init(x: 16, y: 16)], scrolls: true),
                "tray": B.Region(ids: ChatSections.movable, spacing: [8], scrolls: true),
                "composer": B.Region(ids: ["chat.composer"]),
            ]),
        // The script: the text takes the room over the controls bar.
        "script": B.Board(
            root: B.Root(children: [.region("pane")]),
            regions: ["pane": B.Region(
                ids: ["script.shot", "script.drafts", "script.hooks", "script.notch", "script.comments", "script.editor", "script.controls"],
                fills: "script.editor", parts: ["script.controls": B.Part(rules: [B.Rule(edge: .top)])])]),
        // Plan and Rules: a heading over a padded page that scrolls.
        "plan": B.Board(
            root: B.Root(children: [.region("top"), .view("slot"), .region("page")], spacing: [0, 14, 22], insets: [B.Insets(), B.Insets(y: 22)]),
            regions: ["top": B.Region(ids: ["plan.header"], parts: ["plan.header": below]),
                      "page": B.Region(ids: ["plan.first", "plan.edit", "plan.headline", "plan.weeks", "plan.slots", "plan.ready"], spacing: [14])]),
        "rules": B.Board(
            root: B.Root(children: [.region("top"), .region("page")], spacing: [0, 22], insets: [B.Insets(), B.Insets(y: 22)]),
            regions: ["top": B.Region(ids: ["rules.header"], parts: ["rules.header": below]),
                      "page": B.Region(ids: ["rules.counts", "rules.chart", "rules.list"], spacing: [14])]),
        // Assets: the files scroll, the foot stays under them with its line.
        "assets": B.Board(
            root: B.Root(children: [.region("list"), .region("foot")], loose: true),
            regions: ["list": B.Region(ids: ["assets.style", "assets.empty", "assets.files"], spacing: [22, 30]),
                      "foot": B.Region(ids: ["assets.footer"], parts: ["assets.footer": B.Part(rules: [B.Rule(edge: .top)])])]),
        "help": B.Board(
            root: B.Root(children: [.region("header"), .region("guide"), .region("shortcuts")], spacing: [22], loose: true),
            regions: ["header": B.Region(ids: ["help.header"], parts: ["help.header": below]),
                      "guide": B.Region(ids: ["help.intro", "help.steps", "help.ask"], spacing: [18]),
                      "shortcuts": B.Region(ids: ["help.shortcuts"], spacing: [20])]),
        "settings.archived": B.Board(
            root: B.Root(children: [.region("page")], loose: true),
            regions: ["page": B.Region(ids: ["settings.archived.heading", "settings.archived.empty", "settings.archived.list"],
                                       parts: ["settings.archived.heading": below])]),
        "settings.privacy": B.Board(
            root: B.Root(children: [.region("page")], loose: true),
            regions: ["page": B.Region(ids: ["settings.privacy.heading", "settings.privacy.public_view", "settings.privacy.features"],
                                       parts: ["settings.privacy.heading": below, "settings.privacy.public_view": below])]),
        // Several sessions picked: the heading, two cards in a row, a note.
        "bulk": B.Board(
            root: B.Root(children: [.region("top"), .region("cards"), .region("foot")], spacing: [24], insets: [B.Insets(y: 40)]),
            regions: ["top": B.Region(ids: ["bulk.header", "bulk.empty"], spacing: [24]),
                      "cards": B.Region(kind: .stack(.horizontal), ids: ["bulk.selected", "bulk.actions"], spacing: [16]),
                      "foot": B.Region(ids: ["bulk.note"])]),
        // The start panel sits in the middle of its pane, between two spacers: nothing to sum.
        "start": B.Board(
            root: B.Root(children: []),
            regions: ["middle": B.Region(ids: ["start.hero", "start.actions", "start.continue"], spacing: [24]),
                      "foot": B.Region(ids: [], spacing: [24])]),
        // The session header: title and meta on the left, tabs and actions on the right.
        "session": B.Board(
            root: B.Root(axis: .horizontal, children: [.region("left"), .region("right")], spacing: [12], loose: true),
            regions: ["left": B.Region(kind: .stack(.horizontal), ids: ["session.title", "session.meta"], spacing: [10], scrolls: true),
                      "right": B.Region(kind: .stack(.horizontal), ids: ["session.tabs", "session.actions"], spacing: [12])]),
        "settings.skills": B.Board(
            root: B.Root(children: [.region("list")]),
            regions: ["list": B.Region(
                ids: ["settings.skills.packs", "settings.skills.skills", "settings.skills.footer"],
                parts: ["settings.skills.footer": B.Part(rules: [B.Rule(edge: .top, opacity: 0.5)])])]),
    ]
}
