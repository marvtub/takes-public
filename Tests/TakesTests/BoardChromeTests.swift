import AppKit
import SwiftUI
import Testing
@testable import Takes

/// The boards' chrome as data (BoardChrome.swift, 2026-11-15): what draws, where, and the fill check.
@MainActor @Suite struct BoardChromeTests {
    typealias B = BoardChrome

    // MARK: The table

    @Test func theTableNamesWhatItHas() {
        for (name, board) in BoardChrome.boards {
            let regions = board.regions
            for (r, region) in regions {
                for id in region.parts.keys { #expect(region.ids.contains(id), "\(name).\(r): chrome for \(id), which is not in the region") }
                if let f = region.fills { #expect(region.ids.contains(f), "\(name).\(r) fills") }
                let every = Set(regions.values.flatMap(\.ids))
                for part in region.parts.values {
                    for need in part.rules.flatMap(\.needs) + part.room.flatMap(\.needs) { #expect(every.contains(need), "\(name).\(r) needs \(need)") }
                }
                for need in region.needs { #expect(every.contains(need), "\(name).\(r) needs \(need)") }
            }
            func named(_ c: B.Child) -> [String] {
                switch c {
                case .region(let n): [n]
                case .view: []
                case .group(_, let kids, _): kids.flatMap(named)
                }
            }
            let inRoot = board.root.children.flatMap(named)
            #expect(Set(inRoot).count == inRoot.count, "\(name): a region is in the root twice")
            for n in inRoot { #expect(regions[n] != nil, "\(name): the root names \(n), which is no region") }
        }
    }

    /// A rule or room that is a child of the stack gets the stack's spacing on both sides, and in a
    /// ZStack it pushes nothing: there it must be an overlay or an inset.
    @Test func chromeInFlowOnlyWhereTheStackHasNoSpacing() {
        for (name, board) in BoardChrome.boards {
            for (r, region) in board.regions {
                let flow = region.parts.values.contains { $0.rules.contains { !$0.overlay } || $0.room.contains { !$0.inset } }
                guard flow else { continue }
                #expect(region.kind != .layered, "\(name).\(r): chrome in flow in a layered region")
                #expect(region.spacing == [0], "\(name).\(r): chrome in flow in a spaced stack")
            }
        }
    }

    @Test func aPlanUsesExactlyOneActiveHomeAndNeverReservesRoomForMissingContent() {
        let routing = BoardRouting(hosts: ["main", "alternate"], contexts: [["main"], ["alternate"], ["main", "alternate"]],
                                   homes: ["fixed": "main", "editor": "main", "preview": "alternate"],
                                   eligible: ["editor": ["main", "alternate"], "preview": ["alternate"]],
                                   pinned: ["fixed"], fillEligible: ["main": ["editor"], "alternate": ["editor", "preview"]],
                                   defaultFill: ["main": "editor", "alternate": "preview"])
        let layout = BoardLayoutOverride(order: ["editor", "preview"], regions: ["alternate": ["editor"]],
                                         fills: ["alternate": .section("editor")])
        let wide = routing.resolve(board: "test", offered: ["fixed", "editor"], active: ["main", "alternate"], layout: layout)
        #expect(wide.children == ["main": ["fixed"], "alternate": ["editor"]])
        #expect(wide.fillers == ["alternate": "editor"])
        #expect(wide.warnings.first?.contains("editor fills the region main") == true)
        let narrow = routing.resolve(board: "test", offered: ["fixed", "editor"], active: ["main"], layout: layout)
        #expect(narrow.children == ["main": ["editor", "fixed"]])
        #expect(narrow.fillers == ["main": "editor"])
        #expect(narrow.fallbacks["editor"] == "alternate is inactive.")
        let absent = routing.resolve(board: "test", offered: ["fixed", "editor"], active: ["alternate"], layout: nil)
        #expect(absent.children.isEmpty && absent.fillers.isEmpty)
        #expect(absent.fallbacks["editor"]?.contains("default host") == true)
        let natural = routing.resolve(board: "test", offered: ["fixed", "editor"], active: ["main"],
                                      layout: BoardLayoutOverride(fills: ["main": .natural]))
        #expect(natural.fillers.isEmpty && natural.warnings.isEmpty)
        let hidden = routing.resolve(board: "test", offered: ["fixed", "editor"], active: ["main"],
                                     layout: BoardLayoutOverride(order: []))
        #expect(hidden.children == ["main": ["fixed"]])
        #expect(hidden.chrome(in: "main").hidden == ["editor", "preview"])
    }

    // MARK: What draws

    @Test func aRuleFollowsItsNeedsAndTheLayout() {
        let part = B.Part(rules: [B.Rule(edge: .top, needs: ["b.script"])], room: [B.Room(edge: .bottom, size: 72, whileTrue: "not_recording")])
        #expect(BoardChrome.drawn(part, id: "b.takes", layout: nil, app: nil) == part)
        let hidden = BoardLayoutOverride(hidden: ["b.script"])
        #expect(BoardChrome.drawn(part, id: "b.takes", layout: hidden, app: nil).rules.isEmpty)
        #expect(BoardChrome.drawn(part, id: "b.takes", layout: hidden, app: nil).room.count == 1)
        let off = BoardLayoutOverride(rulesOff: ["b.takes"])
        #expect(BoardChrome.drawn(part, id: "b.takes", layout: off, app: nil).rules.isEmpty)
        #expect(BoardChrome.drawn(part, id: "b.other", layout: off, app: nil).rules.count == 1)
        // No app in the environment (a test, a picture): the condition holds.
        #expect(BoardChrome.conditions["not_recording"]?(nil) == true)
        let needy = B.Part(room: [B.Room(edge: .top, size: 56, inset: true, needs: ["b.bar"])])
        #expect(BoardChrome.drawn(needy, id: "b.empty", layout: BoardLayoutOverride(hidden: ["b.bar"]), app: nil).room.isEmpty)
    }

    @Test func layoutsAnswerForRegionsAndForChromeInSwift() {
        BoardChrome.register(["chrome-test-regions": B.Board(root: B.Root(children: [.region("cards"), .region("side")]), regions: [
            "cards": B.Region(ids: ["t.a", "t.b"]), "side": B.Region(ids: ["t.c"], needs: ["t.a"])])])
        let none = BoardLayouts(of: { _ in nil })
        #expect(none.draws("chrome-test-regions", ["t.a"]))
        #expect(none.regionDraws("chrome-test-regions", "cards", available: nil))
        // Data decides: nothing is offered now.
        #expect(!none.regionDraws("chrome-test-regions", "cards", available: []))
        let some = BoardLayouts(of: { _ in BoardLayoutOverride(hidden: ["t.a"]) })
        #expect(some.regionDraws("chrome-test-regions", "cards", available: nil))
        #expect(!some.draws("chrome-test-regions", ["t.a"]))
        // Its needs are hidden.
        #expect(!some.regionDraws("chrome-test-regions", "side", available: nil))
        let all = BoardLayouts(of: { _ in BoardLayoutOverride(hidden: ["t.a", "t.b"]) })
        #expect(!all.regionDraws("chrome-test-regions", "cards", available: nil))
        #expect(!all.regionDraws("chrome-test-regions", "cards", available: ["t.a"]))
    }

    // MARK: How it draws

    private func block(_ h: CGFloat) -> some View { Color.blue.frame(height: h) }

    private func frames(_ view: some View, width: CGFloat = 200, height: CGFloat = 300) async throws -> [BoardFrame] {
        try #require(await BoardShooter.shoot(view, width: width, height: .fixed(height), dark: false, limit: 30)).frames
    }

    /// The chrome is one more child of the board's own stack, as the hand-written `section; Rule()` was.
    @Test func chromeDrawsAsSiblingsOfTheSection() async throws {
        BoardChrome.register(["chrome-test-flow": B.Board(root: B.Root(children: [.region("r")]), regions: ["r": B.Region(
            ids: ["f.a", "f.b"], parts: ["f.a": B.Part(rules: [B.Rule(edge: .bottom)]),
                                         "f.b": B.Part(rules: [B.Rule(edge: .top)], room: [B.Room(edge: .bottom, size: 20)])])])])
        let drawn = try await frames(VStack(spacing: 0) {
            BoardSections(board: "chrome-test-flow", available: ["f.a", "f.b"], region: "r") { id in
                // Two views for one section: one frame, their join.
                if id == "f.a" { block(30); block(10) } else { block(50) }
            }
            Spacer(minLength: 0)
        })
        let byHand = try await frames(VStack(spacing: 0) {
            block(30).modifier(BoardMark(kind: "section", id: "f.a", board: "chrome-test-flow"))
            block(10).modifier(BoardMark(kind: "section", id: "f.a", board: "chrome-test-flow"))
            Rule().modifier(BoardMark(kind: "rule", id: "f.a", edge: .bottom, board: "chrome-test-flow"))
            Rule().modifier(BoardMark(kind: "rule", id: "f.b", edge: .top, board: "chrome-test-flow"))
            block(50).modifier(BoardMark(kind: "section", id: "f.b", board: "chrome-test-flow"))
            Color.clear.frame(height: 20).modifier(BoardMark(kind: "room", id: "f.b", edge: .bottom, board: "chrome-test-flow"))
            Spacer(minLength: 0)
        })
        func places(_ f: [BoardFrame]) -> [String] { f.map { "\($0.kind) \($0.id) \($0.y) \($0.h)" } }
        #expect(places(drawn) == places(byHand))
        #expect(places(drawn) == ["section f.a 0.0 40.0", "rule f.a 40.0 1.0", "rule f.b 41.0 1.0", "section f.b 42.0 50.0", "room f.b 92.0 20.0"])
        #expect(drawn.allSatisfy { $0.region == "r" })
        let fill = try #require(BoardFill.check(board: "chrome-test-flow", frames: drawn, scene: CGSize(width: 200, height: 112)))
        #expect(fill.filled)
    }

    /// In a ZStack a sibling pushes nothing: the room is padding on the section's own content.
    @Test func anInsetRoomPadsTheSectionAndAddsNoChild() async throws {
        BoardChrome.register(["chrome-test-inset": B.Board(root: B.Root(children: [.region("r")], loose: true), regions: ["r": B.Region(
            kind: .layered, ids: ["i.a"], parts: ["i.a": B.Part(rules: [B.Rule(edge: .top, overlay: true)], room: [B.Room(edge: .top, size: 56, inset: true)])])])])
        let drawn = try await frames(ZStack(alignment: .top) {
            BoardSections(board: "chrome-test-inset", available: ["i.a"], region: "r") { _ in block(40) }
        })
        #expect(drawn.map { "\($0.kind) \($0.y) \($0.h)" } == ["section 56.0 40.0"])
    }

    @Test func aBoardWithNoTableRowDrawsAsBefore() async throws {
        let drawn = try await frames(VStack(spacing: 8) {
            BoardSections(board: "chrome-test-none", available: ["n.a", "n.b"]) { _ in block(30) }
            Spacer(minLength: 0)
        })
        #expect(drawn.map { "\($0.id) \($0.y) \($0.region ?? "-")" } == ["n.a 0.0 -", "n.b 38.0 -"])
    }

    @Test func aRegionIsNotBuiltWhenItsSectionsAreHidden() async throws {
        BoardChrome.register(["chrome-test-region": B.Board(root: B.Root(children: [.region("top"), .region("cards")], spacing: [24]), regions: [
            "top": B.Region(ids: ["g.top"]), "cards": B.Region(kind: .stack(.horizontal), ids: ["g.a", "g.b"], spacing: [16])])])
        func page(_ hidden: Set<String>) -> some View {
            VStack(spacing: 24) {
                BoardSections(board: "chrome-test-region", available: ["g.top"], region: "top") { _ in block(30) }
                BoardRegion(board: "chrome-test-region", name: "cards") {
                    HStack(spacing: 16) {
                        BoardSections(board: "chrome-test-region", available: ["g.a", "g.b"].filter { !hidden.contains($0) }) { _ in block(40) }
                    }
                }
                block(10).boardChild("foot", board: "chrome-test-region")
                Spacer(minLength: 0)
            }
            .environment(\.boardLayouts, BoardLayouts(of: { _ in hidden.isEmpty ? nil : BoardLayoutOverride(hidden: hidden) }))
        }
        let all = try await frames(page([]))
        #expect(all.first { $0.kind == "region" }?.y == 54)
        #expect(all.first { $0.id == "foot" }?.y == 118)
        #expect(all.filter { $0.kind == "section" && $0.region == "cards" }.count == 2, "the region's name reaches the call inside it")
        // Both cards hidden: no empty row, so the foot sits one spacing under the top.
        let gone = try await frames(page(["g.a", "g.b"]))
        #expect(!gone.contains { $0.kind == "region" })
        #expect(gone.first { $0.id == "foot" }?.y == 54)
    }

    // MARK: The fill check

    @Test func aLeftOverRuleIsAnUnownedStrip() {
        // A rule is one point: the tolerance is half a point, or it would pass.
        let script = CGRect(x: 0, y: 0, width: 520, height: 600), takes = CGRect(x: 0, y: 601, width: 520, height: 71)
        let strips = BoardFill.strips([script, takes], axis: .vertical, in: nil, spacing: [0], insets: [])
        #expect(strips == [BoardFill.Strip(x: 0, y: 600, w: 520, h: 1)])
        #expect(BoardFill.strips([script, takes.offsetBy(dx: 0, dy: -1)], axis: .vertical, in: nil, spacing: [0], insets: []).isEmpty)
        // One of the stack's spacings is no left-over; another gap is.
        let far = takes.offsetBy(dx: 0, dy: 21)
        #expect(BoardFill.strips([script, far], axis: .vertical, in: nil, spacing: [22, 30], insets: []).isEmpty)
        #expect(BoardFill.strips([script, far], axis: .vertical, in: nil, spacing: [14], insets: []).count == 1)
    }

    @Test func aPictureCutThroughASectionHasNoUnownedRoomAtTheCut() {
        let picture = CGRect(x: 0, y: 0, width: 1100, height: 4000)
        let header = CGRect(x: 0, y: 0, width: 1100, height: 58)
        let page = CGRect(x: 0, y: 58, width: 1100, height: 7891)
        #expect(BoardFill.strips([header, page], axis: .vertical, in: picture, spacing: [0], insets: []).isEmpty)
        let gap = BoardFill.strips([header, page.offsetBy(dx: 0, dy: 1)], axis: .vertical,
                                  in: picture, spacing: [0], insets: [])
        #expect(gap == [BoardFill.Strip(x: 0, y: 58, w: 1100, h: 1)])
    }

    @Test func theRootSumsRegionsNamedChildrenAndGroups() {
        let table = B.Board(
            root: B.Root(children: [.region("header"), .group(.horizontal, [.region("list"), .view("split"), .region("side")])],
                         spacing: [0], insets: [B.Insets()]),
            regions: ["header": B.Region(ids: ["x.header"], parts: ["x.header": B.Part(rules: [B.Rule(edge: .bottom)])]),
                      "list": B.Region(ids: ["x.list"]), "side": B.Region(ids: ["x.side"])])
        func f(_ kind: String, _ id: String, _ region: String?, _ r: CGRect) -> BoardFrame {
            BoardFrame(kind: kind, board: "x", id: id, region: region, edge: nil, x: r.minX, y: r.minY, w: r.width, h: r.height)
        }
        var frames = [f("section", "x.header", "header", CGRect(x: 0, y: 0, width: 800, height: 50)),
                      f("rule", "x.header", "header", CGRect(x: 0, y: 50, width: 800, height: 1)),
                      f("section", "x.list", "list", CGRect(x: 0, y: 51, width: 360, height: 549)),
                      f("child", "split", nil, CGRect(x: 360, y: 51, width: 1, height: 549)),
                      f("section", "x.side", "side", CGRect(x: 361, y: 51, width: 439, height: 549))]
        let scene = CGSize(width: 800, height: 600)
        #expect(BoardFill.check(board: "x", table: table, frames: frames, scene: scene).filled)
        // The header is hidden but its rule stayed in Swift, with no name: one point at the top is nobody's.
        frames.removeFirst(2)
        let left = BoardFill.check(board: "x", table: table, frames: frames, scene: scene)
        #expect(!left.root.filled)
        #expect(left.root.unowned == [BoardFill.Strip(x: 0, y: 0, w: 800, h: 51)])
        // The rule between the columns without its name: one point between them.
        frames = frames.filter { $0.kind != "child" }
        #expect(BoardFill.check(board: "x", table: table, frames: frames, scene: CGSize(width: 800, height: 549)).root.unowned.contains { $0.w == 1 })
        // A filler that a layout hides: the check says so in words too.
        var fills = table
        fills.regions["list"]?.ids = ["x.list", "x.more"]
        fills.regions["list"]?.fills = "x.list"
        #expect(BoardFill.check(board: "x", table: fills, frames: [], scene: scene, hidden: ["x.list"]).warnings.count == 1)
    }
}
