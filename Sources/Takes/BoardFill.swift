import SwiftUI

/// Does every point of a board's picture belong to a section or to chrome the board declared
/// (2026-11-15, design/mods-space-spec.md, the fill check)? A hidden section that leaves a rule,
/// a gap or an empty container behind shows up here as an unowned strip, with no rule per case.
/// Plain functions over the frames of a picture.
enum BoardFill {
    /// Half a point: a rule is one point, so a whole point would let a left-over rule pass.
    static let tolerance = 0.5

    struct Strip: Equatable, Codable {
        var x: Double, y: Double, w: Double, h: Double
    }

    /// One stack that was summed: a region, a group or the root.
    struct Level: Equatable {
        var name: String
        var rect: CGRect?
        var filled = true
        var unowned: [Strip] = []
    }

    struct Report: Equatable {
        var regions: [Level] = []
        var root = Level(name: "root")
        var warnings: [String] = []
        var filled: Bool { root.filled && regions.allSatisfy(\.filled) }
    }

    @MainActor static func check(board: String, frames: [BoardFrame], scene: CGSize, hidden: Set<String> = [], plan: BoardPlan? = nil) -> Report? {
        guard let table = BoardChrome.boards[board] else { return nil }
        return check(board: board, table: table, frames: frames, scene: scene, hidden: hidden, plan: plan)
    }

    static func check(board: String, table: BoardChrome.Board, frames: [BoardFrame], scene: CGSize, hidden: Set<String> = [], plan: BoardPlan? = nil) -> Report {
        let mine = frames.filter { $0.board == board }
        var report = Report(warnings: plan?.warnings ?? [])
        var rects: [String: CGRect] = [:]
        for name in table.regions.keys.sorted() {
            let region = table.regions[name]!
            let items = mine.filter { $0.region == name && ["section", "rule", "room", "mod"].contains($0.kind) }.map(\.rect)
            let container = mine.first { $0.kind == "region" && $0.id == name }?.rect
            let rect = container ?? items.reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
            rects[name] = rect
            var level = Level(name: name, rect: rect)
            if case .stack(let axis) = region.kind, !items.isEmpty {
                level.unowned = strips(items, axis: axis, in: board == "chat" && region.scrolls ? nil : container, spacing: region.spacing,
                                       insets: region.insets.map { axis == .vertical ? $0.y : $0.x }, open: region.scrolls)
                level.filled = level.unowned.isEmpty
            }
            if case .overlay = region.kind, let container {
                let bounds = container.insetBy(dx: -tolerance, dy: -tolerance)
                level.filled = items.filter { !$0.isEmpty }.allSatisfy(bounds.contains)
            }
            if plan != nil, items.isEmpty, let container, !region.scrolls,
               case .stack = region.kind, container.width > tolerance, container.height > tolerance {
                level.unowned = [Strip(x: container.minX, y: container.minY, w: container.width, h: container.height)]
                level.filled = false
            }
            if plan == nil, let fills = region.fills, hidden.contains(fills), region.ids.contains(where: { !hidden.contains($0) }) {
                report.warnings.append("\(fills) fills the region \(name); with it hidden the room it had stays empty.")
                // Nothing else grows: the room from the last section to the picture's edge is
                // nobody's. Said here too, since a row's own frame shrinks to what is left in it.
                if case .stack(let axis) = region.kind, let all = items.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }) {
                    let end = axis == .vertical ? all.maxY : all.maxX, edge = axis == .vertical ? scene.height : scene.width
                    if edge - end > tolerance {
                        level.unowned.append(axis == .vertical ? Strip(x: all.minX, y: end, w: all.width, h: edge - end)
                                                               : Strip(x: end, y: all.minY, w: edge - end, h: all.height))
                        level.filled = false
                    }
                }
            }
            report.regions.append(level)
        }
        let root = CGRect(origin: .zero, size: scene)
        report.root.rect = root
        report.root.unowned = sum(table.root.children, axis: table.root.axis, in: table.root.loose ? nil : root,
                                  spacing: table.root.spacing, insets: table.root.insets, rects: rects, frames: mine)
        report.root.filled = report.root.unowned.isEmpty
        return report
    }

    /// The children of one stack, summed; a group is summed again inside its own frame.
    private static func sum(_ children: [BoardChrome.Child], axis: Axis, in container: CGRect?, spacing: [CGFloat],
                            insets: [BoardChrome.Insets], rects: [String: CGRect], frames: [BoardFrame]) -> [Strip] {
        var out: [Strip] = []
        var drawn: [CGRect] = []
        for child in children {
            switch child {
            case .region(let name):
                if let r = rects[name] { drawn.append(r) }
            case .view(let name):
                // A named child with no frame (a slot with no mod) counts as nothing.
                if let r = frames.first(where: { $0.kind == "child" && $0.id == name })?.rect { drawn.append(r) }
            case .group(let inner, let kids, let gaps):
                let parts = kids.compactMap { rect($0, rects: rects, frames: frames) }
                guard let whole = parts.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }) else { continue }
                drawn.append(whole)
                out += sum(kids, axis: inner, in: nil, spacing: gaps, insets: [], rects: rects, frames: frames)
            }
        }
        guard !drawn.isEmpty else { return out }
        return out + strips(drawn, axis: axis, in: container, spacing: spacing, insets: insets.map { axis == .vertical ? $0.y : $0.x })
    }

    private static func rect(_ child: BoardChrome.Child, rects: [String: CGRect], frames: [BoardFrame]) -> CGRect? {
        switch child {
        case .region(let name): rects[name]
        case .view(let name): frames.first { $0.kind == "child" && $0.id == name }?.rect
        case .group(_, let kids, _): kids.compactMap { rect($0, rects: rects, frames: frames) }.reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
        }
    }

    /// The room along the axis that no item owns: a gap between two items that is none of the
    /// stack's spacings, and room before the first or after the last that is none of its insets.
    /// `open`: the container scrolls, so room after the last item is not a left-over.
    static func strips(_ items: [CGRect], axis: Axis, in container: CGRect?, spacing: [CGFloat], insets: [CGFloat],
                       open: Bool = false) -> [Strip] {
        func lo(_ r: CGRect) -> Double { axis == .vertical ? r.minY : r.minX }
        func hi(_ r: CGRect) -> Double { axis == .vertical ? r.maxY : r.maxX }
        func ok(_ gap: Double, _ allowed: [CGFloat]) -> Bool { allowed.contains { abs(gap - $0) <= tolerance } }
        let sorted = items.sorted { (lo($0), hi($0)) < (lo($1), hi($1)) }
        let across = sorted.reduce(sorted[0]) { $0.union($1) }
        func strip(_ from: Double, _ to: Double) -> Strip {
            axis == .vertical ? Strip(x: across.minX, y: from, w: across.width, h: to - from)
                              : Strip(x: from, y: across.minY, w: to - from, h: across.height)
        }
        var out: [Strip] = []
        var edge = hi(sorted[0])
        for r in sorted.dropFirst() {
            let gap = lo(r) - edge
            // Items that overlap (a part drawn over another) leave nothing between them.
            if gap > tolerance, !ok(gap, spacing) { out.append(strip(edge, lo(r))) }
            edge = max(edge, hi(r))
        }
        if let container {
            let lead = lo(sorted[0]) - lo(container), trail = hi(container) - edge
            if !ok(lead, insets.isEmpty ? [0] : insets) { out.insert(strip(lo(container), lo(sorted[0])), at: 0) }
            // A picture can end inside a section. There is no unused strip at that edge.
            if !open, trail > tolerance, !ok(trail, insets.isEmpty ? [0] : insets) { out.append(strip(edge, hi(container))) }
        }
        return out
    }
}
