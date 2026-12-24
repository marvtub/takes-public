// The tile for a video, picture or sound that Takes makes right now (2026-12-19; pictures and sounds 2026-12-23). While a job runs, it stands first in
// its section on the Assets tab, so the place where the new file will show is not empty: a field of
// points with one slow wave of light, one word for what the job does, and how far it is.
import SwiftUI

/// The field of points. One wave of light runs across it and never stops or gets weaker. Now and
/// then the points of the Takes shape stay lit a little longer, and the next wave washes the shape
/// away. Every value is a plain function of time, so no point can jump and a test can read it.
enum RenderWave {
    static let columns = 12, rows = 13
    /// Seconds from one crest to the next at a point.
    static let period = 3.4
    /// Parts of a period: full light at `crest`, dark again from `dark` on.
    static let crest = 0.3, dark = 0.6
    /// Seconds the whole shape stays before a wave may wash it away.
    static let hold = 0.6
    /// The Takes shape, 12 points wide: its tuft, two eyes and a smile. Its first row is row 1 of the field.
    static let shape = [".......##...", ".....####...", "...######...", "..########..", ".##########.",
                        "###.####.###", "###.####.###", "#####..#####", "############", ".##########."]
    private static let mask: [Bool] = (0..<rows).flatMap { r in
        (0..<columns).map { c in
            r >= 1 && r <= shape.count && Array(shape[r - 1])[c] == "#"
        }
    }

    static func inShape(_ column: Int, _ row: Int) -> Bool {
        column >= 0 && column < columns && row >= 0 && row < rows && mask[row * columns + column]
    }

    /// When the wave reaches a point, in seconds: it runs along the diagonal, with a slight bend.
    static func phase(_ column: Int, _ row: Int) -> Double {
        let c = Double(column), r = Double(row)
        return (c * 0.7 + r * 0.7) * 0.3 + 0.28 * sin(c * 0.5 - r * 0.42)
    }

    /// The light of a point from the wave alone, 0 to 1.
    static func wave(_ t: Double, phase: Double) -> Double {
        let x = (t - phase) / period
        let u = x - x.rounded(.down)
        guard u < dark else { return 0 }
        let s = sin(.pi * u / dark)
        return s * s
    }

    /// The first crest at a point at or after `t`.
    static func crestTime(atOrAfter t: Double, phase: Double) -> Double {
        let k = ((t - phase) / period - crest).rounded(.up)
        return phase + (k + crest) * period
    }

    /// The light of a point at `t`. `shown`: when the Takes shape started to show, if it ever did.
    /// A point of the shape stays at full light from its first crest after `shown` to its first crest
    /// after the whole shape has stood for `hold`: it only does not go down, then it goes down with the wave.
    static func light(_ column: Int, _ row: Int, at t: Double, shown: Double?) -> Double {
        let p = phase(column, row)
        if let shown, inShape(column, row) {
            let from = crestTime(atOrAfter: shown, phase: p)
            let to = crestTime(atOrAfter: shown + period + hold, phase: p)
            if t >= from && t <= to { return 1 }
        }
        return wave(t, phase: p)
    }

    /// Seconds from the start of the shape until its last point is dark again.
    static let showTime = 2 * period + hold + period * (dark - crest)
}

/// Draws the field. It redraws 30 times a second only while it is on screen; with Reduce Motion it is one still frame.
struct RenderWaveField: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var start = Date()
    /// When the Takes shape last started to show, in seconds after `start`.
    @State private var shown: Double?
    /// A still frame at this time, for pictures in tests. `shape`: with the Takes shape complete.
    var frozen: (t: Double, shape: Bool)? = nil

    var body: some View {
        if let frozen {
            Canvas { ctx, size in Self.draw(&ctx, size, t: frozen.t, shown: frozen.shape ? frozen.t - RenderWave.period - 0.1 : nil) }
        } else if still {
            Canvas { ctx, size in Self.draw(&ctx, size, t: 2.2, shown: nil) }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
                Canvas { ctx, size in Self.draw(&ctx, size, t: tl.date.timeIntervalSince(start), shown: shown) }
            }
            .task {
                // A small surprise, not a feature: 8 to 14 seconds of plain wave between two shapes, at random.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Double.random(in: 8...14)))
                    if Task.isCancelled { break }
                    shown = Date().timeIntervalSince(start)
                    try? await Task.sleep(for: .seconds(RenderWave.showTime))
                }
            }
        }
    }

    /// The design is 128 points wide: the field is 99 wide, 15 from the top, with 8.25 between two points.
    static func draw(_ ctx: inout GraphicsContext, _ size: CGSize, t: Double, shown: Double?) {
        let s = size.width / 128
        let pitch = 8.25 * s, left = (size.width - 99 * s) / 2, top = 15 * s
        for r in 0..<RenderWave.rows {
            for c in 0..<RenderWave.columns {
                let v = RenderWave.light(c, r, at: t, shown: shown)
                let radius = 0.8 * s * (1 + 1.1 * v)
                let x = left + (Double(c) + 0.5) * pitch, y = top + (Double(r) + 0.5) * pitch
                ctx.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                         with: .color(.white.opacity(0.14 + 0.86 * v)))
            }
        }
    }
}

/// A file on its way: what the Assets tab knows about it from its job.
struct RenderPending: Identifiable, Equatable {
    /// The job's key.
    let id: String
    /// The section it will show in ("edits").
    let group: String
    let title: String
    /// One word for what the job does now.
    let word: String
    /// 0 to 1, or nil while the job has not said.
    let progress: Double?
    /// Files the job writes inside a section. The section hides them until the job ends, so a half-written video is not a tile.
    let writes: Set<String>
}

enum RenderTiles {
    static let types: Set<String> = ["mp4", "mov", "m4v", "webm", "png", "jpg", "jpeg", "webp", "gif"]

    /// The section a job's video or picture will show in, or nil when it shows in none.
    static func group(of output: String) -> String? {
        guard types.contains((output as NSString).pathExtension.lowercased()) else { return nil }
        let parts = output.split(separator: "/").map(String.init)
        guard parts.count > 1, let first = parts.first else { return nil }
        // A render is in _edit/renders until Takes has checked it. Then it becomes the next version in edits/.
        if first == "edits" || (first == "_edit" && parts[1] == "renders") { return "edits" }
        // Other "_" folders hold working files (a cut's clips): they never show.
        if first.hasPrefix("_") || first.hasPrefix(".") { return nil }
        return first
    }

    /// One word, so the line on the tile never wraps or pushes the number: "Mixing the sound" is "Mixing".
    static func word(_ job: Job) -> String {
        if job.status == .starting { return "Starting" }
        let first = job.stage?.split(separator: " ").first.map(String.init)?
            .trimmingCharacters(in: .punctuationCharacters)
        if let first, !first.isEmpty { return first }
        return job.isGenerate ? "Making" : "Rendering"
    }

    /// The name a model call's file will get: "Making image: hero" is "hero". The job knows its file only at the end.
    static func name(_ label: String) -> String {
        for start in ["Making image: ", "Voiceover: ", "Making SFX: "] where label.hasPrefix(start) {
            return String(label.dropFirst(start.count))
        }
        return label
    }

    /// One tile for each job that runs and makes a file for a section, oldest first. A model call (an image,
    /// a clip, a voice-over, a sound) always lands in generated/, also before its job names the file (2026-12-23).
    static func pending(_ jobs: [Job]) -> [RenderPending] {
        jobs.filter(\.status.live).sorted { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) }.compactMap { j in
            guard let group = j.isGenerate ? "generated" : j.outputs.lazy.compactMap(Self.group(of:)).first else { return nil }
            let progress = j.progress.flatMap { $0 > 0 ? min(1, $0) : nil }
            // A file that goes straight to edits/ has its name already; a render gets its version number when Takes saves it.
            let named = j.outputs.first { $0.hasPrefix("edits/") && Self.group(of: $0) != nil }
                .map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            return RenderPending(id: j.key, group: group, title: named ?? name(j.label), word: word(j), progress: progress,
                                 writes: Set(j.outputs.filter { !$0.hasPrefix("_") }))
        }
    }

    /// The sections in Takes's order, with a section for a video on its way even when it has no file yet.
    static func order(_ names: [String], known: [String], adding extra: Set<String>) -> [String] {
        let all = Set(names).union(extra)
        return known.filter(all.contains) + all.filter { !$0.isEmpty && !known.contains($0) }.sorted() + (all.contains("") ? [""] : [])
    }

    /// "3 videos, 1 on the way", or "1 on the way" for a section with no file yet.
    static func count(_ files: String?, onTheWay n: Int) -> String {
        guard n > 0 else { return files ?? "" }
        return files.map { "\($0), \(n) on the way" } ?? "\(n) on the way"
    }
}

/// The tile: the same size and corners as a file's tile, so the grid does not move when the video arrives.
struct RenderTile: View {
    var pending: RenderPending
    /// Edit tiles have a second line under the title. This tile keeps its room, so the row keeps one height.
    var noteLine = false
    var frozen: (t: Double, shape: Bool)? = nil

    /// The dark glass is the same in light and dark mode: it is a small stage, like the player.
    static let glass = Color(red: 10 / 255, green: 15 / 255, blue: 26 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let s = g.size.width / 128
                ZStack {
                    Self.glass
                    RadialGradient(colors: [Color(red: 200 / 255, green: 220 / 255, blue: 1).opacity(0.09), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: g.size.height * 0.64)
                    RenderWaveField(frozen: frozen)
                    caption(s).padding(.horizontal, 11 * s).padding(.bottom, 10 * s)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .aspectRatio(4.0 / 5.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.1)))
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(pending.title).font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.tail)
                if noteLine { Text(" ").font(Theme.sans(11)) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pending.title). \(pending.word)\(pending.progress.map { ", \(Int(($0 * 100).rounded())) percent" } ?? "")")
        .help("Takes makes this now. It shows here when it is ready.")
    }

    /// The word starts at the left and the number ends at the right, each in its own fixed place, over a thin line of
    /// progress. Nothing wraps, so nothing moves when the word or the number changes.
    private func caption(_ s: CGFloat) -> some View {
        let size = min(13, max(10.5, 10 * s))
        return VStack(spacing: 6 * s) {
            HStack(spacing: 6) {
                Text(pending.word).font(Theme.sans(size, .medium)).foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(pending.word).transition(.opacity)
                Text(pending.progress.map { "\(Int(($0 * 100).rounded()))%" } ?? "")
                    .font(Theme.sans(size, .semibold)).monospacedDigit().foregroundStyle(.white)
                    .lineLimit(1).fixedSize()
                    .frame(width: size * 3, alignment: .trailing)
            }
            .frame(height: size * 1.3)
            .animation(.easeInOut(duration: 0.25), value: pending.word)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule().fill(.white).frame(width: g.size.width * (pending.progress ?? 0))
                        .animation(.linear(duration: 0.4), value: pending.progress)
                }
            }
            .frame(height: 1.5)
        }
    }
}
