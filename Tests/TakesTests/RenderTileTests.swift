import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Takes

/// The tile for a video on its way (RenderTile.swift): the wave's model, which jobs get a tile, and a picture.
@Suite struct RenderTileTests {
    private func job(_ outputs: [String], status: JobStatus = .running, stage: String? = nil, progress: Double? = nil,
                     label: String = "New version of hook", generate: Bool = false, started: Double = 0) -> Job {
        var j = Job(id: "job-\(Int(started))", label: label, outputs: outputs, fromChat: true, status: status,
                    started: Date(timeIntervalSince1970: 1_000 + started), isGenerate: generate,
                    folder: URL(fileURLWithPath: "/tmp/s/.jobs"), stage: stage)
        j.progress = progress
        return j
    }

    // MARK: the wave

    @Test func theShapeIsTakes() {
        #expect(RenderWave.shape.allSatisfy { $0.count == RenderWave.columns })
        let points = (0..<RenderWave.rows).flatMap { r in (0..<RenderWave.columns).filter { RenderWave.inShape($0, r) } }
        #expect(points.count == 82)
        // Two eyes and a smile are holes in the body.
        #expect(!RenderWave.inShape(3, 6) && !RenderWave.inShape(8, 6) && !RenderWave.inShape(5, 8) && !RenderWave.inShape(6, 8))
        #expect(RenderWave.inShape(4, 6) && RenderWave.inShape(0, 9))
        #expect(!RenderWave.inShape(0, 0) && !RenderWave.inShape(-1, 3) && !RenderWave.inShape(12, 3) && !RenderWave.inShape(3, 13))
    }

    /// The reason for one model: between two frames no point changes more than the plain wave does.
    @Test func noPointEverJumps() {
        func largestStep(shown: Double?) -> Double {
            var largest = 0.0
            for r in 0..<RenderWave.rows {
                for c in 0..<RenderWave.columns {
                    var last = RenderWave.light(c, r, at: 0, shown: shown)
                    var t = 0.0
                    while t < 30 {
                        t += 1.0 / 60
                        let v = RenderWave.light(c, r, at: t, shown: shown)
                        largest = max(largest, abs(v - last))
                        last = v
                    }
                }
            }
            return largest
        }
        let plain = largestStep(shown: nil)
        #expect(plain < 0.03)
        #expect(largestStep(shown: 10) <= plain + 0.0001)
        #expect(largestStep(shown: 11.37) <= plain + 0.0001)
    }

    @Test func theWaveDrawsTheShapeAndTheNextWaveWashesItAway() {
        let shown = 10.0
        let whole = shown + RenderWave.period + RenderWave.hold / 2
        for r in 0..<RenderWave.rows {
            for c in 0..<RenderWave.columns {
                let p = RenderWave.phase(c, r)
                if RenderWave.inShape(c, r) {
                    #expect(RenderWave.light(c, r, at: whole, shown: shown) == 1)
                } else {
                    // The wave never stops or gets weaker for the other points.
                    #expect(RenderWave.light(c, r, at: whole, shown: shown) == RenderWave.wave(whole, phase: p))
                }
                // Before it starts and after it is gone, every point is the plain wave.
                for t in [shown - 0.01, shown + RenderWave.showTime + 0.01, shown + 60] {
                    #expect(RenderWave.light(c, r, at: t, shown: shown) == RenderWave.wave(t, phase: p))
                }
            }
        }
        // A point stays lit from a crest to a crest: it never goes up or comes down by itself.
        let p = RenderWave.phase(5, 5)
        let from = RenderWave.crestTime(atOrAfter: shown, phase: p)
        #expect(from >= shown && from < shown + RenderWave.period)
        #expect(abs(RenderWave.wave(from, phase: p) - 1) < 1e-9)
    }

    // MARK: which jobs get a tile

    @Test func aVideoGoesToTheSectionItWillShowIn() {
        #expect(RenderTiles.group(of: "_edit/renders/job-1.mp4") == "edits")
        #expect(RenderTiles.group(of: "edits/launch-v3.mp4") == "edits")
        #expect(RenderTiles.group(of: "generated/clip-v1.mp4") == "generated")
        #expect(RenderTiles.group(of: "thumbnails/a.png") == "thumbnails")
        // Working files, sounds and loose files have no tile.
        #expect(RenderTiles.group(of: "_work/frame.png") == nil)
        #expect(RenderTiles.group(of: "_work/cut-1.mov") == nil)
        #expect(RenderTiles.group(of: "_edit/hook/cut.mov") == nil)
        #expect(RenderTiles.group(of: "voice/take-01.wav") == nil)
        #expect(RenderTiles.group(of: "loose.mp4") == nil)
    }

    @Test func onlyAJobThatRunsAndMakesAVideoHasATile() {
        let jobs = [job(["edits/launch-v3.mp4"], progress: 0.42, label: "Render edit v3", started: 2),
                    job(["_edit/renders/job-1.mp4"], stage: "Mixing the sound", started: 1),
                    job(["_edit/renders/job-9.mp4"], status: .done, started: 3),
                    job(["voice/take-01.wav"], started: 4),
                    job([], started: 5)]
        let tiles = RenderTiles.pending(jobs)
        #expect(tiles.map(\.title) == ["New version of hook", "launch-v3"])  // oldest first; a named file shows its name
        #expect(tiles.map(\.group) == ["edits", "edits"])
        #expect(tiles.map(\.word) == ["Mixing", "Rendering"])
        #expect(tiles.map(\.progress) == [nil, 0.42])
        // The section hides a file the job still writes; a render's own folder is never shown.
        #expect(tiles.map(\.writes) == [[], ["edits/launch-v3.mp4"]])
        #expect(RenderTiles.pending([]).isEmpty)
    }

    /// An image job names its file only when it is done. Until then its place was a dead tile (2026-12-23).
    @Test func aModelCallHasATileBeforeItNamesItsFile() {
        let tiles = RenderTiles.pending([job([], label: "Making image: journal-window", generate: true, started: 1),
                                         job([], label: "Voiceover: intro", generate: true, started: 2),
                                         job([], label: "Muse Image 2 · api", generate: true, started: 3),
                                         job(["generated/hero-v1.png"], status: .done, label: "Making image: hero", generate: true, started: 4)])
        #expect(tiles.map(\.title) == ["journal-window", "intro", "Muse Image 2 · api"])
        #expect(tiles.allSatisfy { $0.group == "generated" && $0.word == "Making" && $0.writes.isEmpty })
    }

    @Test func theEmptyFileThatHoldsAnImagesNameIsNotATile() throws {
        let fx = try JobFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }
        let dir = fx.session.appending(path: "generated")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: dir.appending(path: "hero-v2.png"))
        try Data("x".utf8).write(to: dir.appending(path: "hero-v1.png"))
        #expect(AssetStore.walk(fx.session, takeFiles: []).filter { $0.group == "generated" }.map(\.name) == ["hero-v1.png"])
    }

    @Test func theLineOnTheTileIsOneWord() {
        #expect(RenderTiles.word(job(["edits/a.mp4"], status: .starting, stage: "Cutting the takes")) == "Starting")
        #expect(RenderTiles.word(job(["edits/a.mp4"], stage: "Cutting the takes")) == "Cutting")
        #expect(RenderTiles.word(job(["edits/a.mp4"], stage: "Ready. Takes checks it before it saves it.")) == "Ready")
        #expect(RenderTiles.word(job(["edits/a.mp4"])) == "Rendering")
        #expect(RenderTiles.word(job(["generated/a.mp4"], generate: true)) == "Making")
        #expect(RenderTiles.word(job(["edits/a.mp4"], stage: "  ")) == "Rendering")
    }

    @Test func aSectionWithNoFileYetStillShows() {
        let known = ["edits", "thumbnails", "stills", "assets", "takes"]
        #expect(RenderTiles.order(["takes"], known: known, adding: ["edits"]) == ["edits", "takes"])
        #expect(RenderTiles.order(["edits", "zeta", "takes", ""], known: known, adding: ["generated"]) == ["edits", "takes", "generated", "zeta", ""])
        #expect(RenderTiles.order(["edits", "takes"], known: known, adding: []) == ["edits", "takes"])
        #expect(RenderTiles.count("3 videos", onTheWay: 1) == "3 videos, 1 on the way")
        #expect(RenderTiles.count(nil, onTheWay: 2) == "2 on the way")
        #expect(RenderTiles.count("3 videos", onTheWay: 0) == "3 videos")
    }

    // MARK: the picture

    /// Off by default: `TAKES_SNAPSHOT=/some/dir ./test.sh --filter RenderTileTests`.
    @MainActor @Test func snapshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets")
        for f in (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        let wave = RenderPending(id: "a", group: "edits", title: "New version of websites", word: "Mixing", progress: 0.42, writes: [])
        let early = RenderPending(id: "b", group: "edits", title: "websites-v4", word: "Starting", progress: nil, writes: [])
        for (name, dark) in [("light", false), ("dark", true)] {
            let v = HStack(alignment: .top, spacing: 18) {
                RenderTile(pending: wave, noteLine: true, frozen: (t: 2.2, shape: false)).frame(width: 130)
                RenderTile(pending: wave, noteLine: true, frozen: (t: 14.2, shape: true)).frame(width: 180)
                RenderTile(pending: early, noteLine: true, frozen: (t: 6, shape: false)).frame(width: 260)
            }
            .padding(24).background(Theme.canvas).environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: v)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let size = host.fittingSize
            let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
            win.contentView = host
            win.orderFrontRegardless()
            for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded() }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            win.orderOut(nil)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appending(path: "render-tile-\(name).png"))
        }
    }

    /// The Assets tab while a render runs: the tile is first in Edits, and the count says one is on the way.
    @MainActor @Test func assetsTabWithARender() async throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let fx = try JobFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }
        let fm = FileManager.default
        try fm.createDirectory(at: fx.session.appending(path: "edits"), withIntermediateDirectories: true)
        for f in ["edits/websites-v1.mp4", "edits/websites-v2.mp4", "edits/websites-v3.mp4", "take-01-camera.mov"] {
            fm.createFile(atPath: fx.session.appending(path: f).path, contents: Data("x".utf8))
        }
        try fx.job("job-1", ["label": "New version of websites", "outputs": ["_edit/renders/job-1.mp4"], "progress": 0.42, "stage": "Mixing the sound"])
        let runner = try fx.hold("job-1")
        defer { fx.drop(runner) }
        // An image on its way too, as make_image leaves it: an empty file, and a job that does not name it yet.
        let stage = NSImage(size: NSSize(width: 160, height: 90), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
        let picture = try #require(stage.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]))
        try fx.job("make-image-1", ["tool": "make_image", "label": "Making image: journal-window", "outputs": [String]()], generate: true)
        let painter = try fx.hold("make-image-1", generate: true)
        defer { fx.drop(painter) }
        for f in ["style-herdr.png", "style-ship.png"] { try picture.write(to: fx.session.appending(path: "generated/" + f)) }
        fm.createFile(atPath: fx.session.appending(path: "generated/journal-window-v1.png").path, contents: Data())
        let app = AppModel()
        app.jobs.reload(fx.session)
        #expect(RenderTiles.pending(app.jobs.visible(fx.session)).map(\.word).sorted() == ["Making", "Mixing"])
        for (name, dark) in [("light", false), ("dark", true)] {
            let size = CGSize(width: 900, height: 900)
            let host = NSHostingView(rootView: AssetsPane(doc: SessionDoc(url: fx.session), wide: true).environment(app)
                .environment(\.colorScheme, dark ? .dark : .light))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = host
            for _ in 0..<15 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(100)) }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appending(path: "render-assets-\(name).png"))
            win.contentView = nil
        }
    }
}
