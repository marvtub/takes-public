import AVFoundation
import AppKit
import CryptoKit
import Network
import Observation
import SwiftUI

/// Search by meaning (2026-10-06): ⌘K finds clips by what they show ("hands typing", "walking
/// outside"), stills, and the words in transcripts and scripts. EmbeddingGemma 2 runs on this Mac
/// in the takes-embed helper (embed/, inside Takes.app); nothing goes to a server.
///
/// The model (~510 MB) is not in the app. After launch Takes downloads it in the background,
/// resumes where it stopped, waits while Low Data Mode is on, and checks each file's SHA-256.
/// Until it is ready, search matches file names and transcript words.
@MainActor @Observable
final class MediaSearch {
    static let shared = MediaSearch()
    init() {}

    enum ModelState: Equatable {
        case unsupported          // a build without the helper (no Xcode Metal toolchain)
        case missing
        case waiting(String)
        case downloading(Double)
        case paused
        case ready
        case failed(String)
    }

    struct Hit: Identifiable, Equatable {
        var id: String { kind + ":" + (title ?? "") + path.path + "#\(start)" + (command ?? "") }
        var path: URL
        var kind: String          // video, image, speech, script, name; session, project, board
        var start: Double
        var text: String?
        var title: String? = nil  // session, project and board rows show this, not the file name
        var board: AppModel.Board? = nil
        var rank: Double? = nil   // how far it stands out in its kind (z-score); nil = a name match
        var command: String? = nil  // a plugin's command (PluginCommand.id): the row runs it
    }

    /// Only hits that stand out. The index scores every file, so without a cut a chip lists them all:
    /// "headphones" gave 9 clips at z 2.1–2.8, then the rest from 1.6 down. Keep z ≥ 2 and within 2 of
    /// the best of its own sort: pictures (frames, stills) and words (speech, scripts) score apart, or one
    /// sentence with "laptop" in it hides every laptop clip. If none pass, the best 3. The same words in
    /// several edit versions show once.
    nonisolated static func relevant(_ hits: [Hit]) -> [Hit] {
        var seen = Set<String>()
        let once = hits.filter { h in
            guard h.kind == "speech", let t = h.text else { return true }
            let edits = h.path.deletingLastPathComponent()
            return seen.insert(edits.path + "|" + t).inserted
        }
        func words(_ h: Hit) -> Bool { h.kind == "speech" || h.kind == "script" }
        var best: [Bool: Double] = [:]
        for h in once { if let r = h.rank { best[words(h)] = max(best[words(h)] ?? r, r) } }
        guard !best.isEmpty else { return once }
        let kept = once.filter { h in
            guard let r = h.rank, let b = best[words(h)] else { return true }
            return r >= max(2.0, b - 2.0)
        }
        return kept.contains { $0.rank != nil } ? kept : Array(once.prefix(3))
    }

    /// The chips under the ⌘K field. A hit belongs to one kind, from where its file is.
    enum Filter: String, CaseIterable, Identifiable {
        case all, takes, edits, broll, stills, scripts
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "All"
            case .takes: return "Takes"
            case .edits: return "Edits"
            case .broll: return "B-roll"
            case .stills: return "Stills"
            case .scripts: return "Scripts"
            }
        }
    }

    /// Which chip a hit belongs to. Sessions, projects and boards show only under All.
    nonisolated static func filter(of hit: Hit) -> Filter {
        if hit.title != nil { return .all }
        let parts = hit.path.pathComponents
        let ext = hit.path.pathExtension.lowercased()
        if hit.kind == "script" || hit.path.lastPathComponent == "script.md" { return .scripts }
        if parts.contains("broll") { return .broll }
        if parts.contains("stills") || hit.kind == "image" || ["png", "jpg", "jpeg", "heic", "webp"].contains(ext) { return .stills }
        if parts.contains("edits") { return .edits }
        return .takes
    }

    /// True when the hit passes the chip and the project picked in the menu (nil = every project).
    nonisolated static func keeps(_ hit: Hit, _ filter: Filter, project: URL?) -> Bool {
        // A plugin's command is in no project and under no chip: it shows under All, whatever project is picked.
        if hit.command != nil { return filter == .all }
        if filter != .all, Self.filter(of: hit) != filter { return false }
        guard let project else { return true }
        if hit.board != nil { return false }
        let p = project.standardizedFileURL.path, h = hit.path.standardizedFileURL.path
        return h == p || h.hasPrefix(p + "/")
    }

    /// The results page's sort (2026-10-27). Best match keeps the panel's order, so no row moves
    /// when the page opens; a date sort groups the rows by when they were made.
    enum Sort: String, CaseIterable, Identifiable {
        case best, newest, oldest
        var id: String { rawValue }
        var title: String {
            switch self {
            case .best: return "Best match"
            case .newest: return "Newest first"
            case .oldest: return "Oldest first"
            }
        }
    }

    struct Section: Identifiable, Equatable {
        var title: String?
        var hits: [Hit]
        var id: String { title ?? "" }
    }

    /// Best match: one group without a title, in the order given. A date sort: Today, This week,
    /// This month, then one group per month ("September 2026"), and Undated last.
    nonisolated static func sections(_ hits: [Hit], sort: Sort, now: Date = Date(),
                                     date: (Hit) -> Date? = { MediaSearch.day(of: $0.path) }) -> [Section] {
        guard sort != .best, !hits.isEmpty else { return hits.isEmpty ? [] : [Section(title: nil, hits: hits)] }
        let cal = Calendar.current
        let dated = hits.enumerated().map { (i: $0.offset, h: $0.element, d: date($0.element)) }
        let sorted = dated.sorted { a, b in
            switch (a.d, b.d) {
            case let (x?, y?): return x == y ? a.i < b.i : (sort == .newest ? x > y : x < y)
            case (nil, nil): return a.i < b.i
            case (nil, _): return false
            case (_, nil): return true
            }
        }
        let month = DateFormatter()
        month.dateFormat = "LLLL yyyy"
        func bucket(_ d: Date?) -> String {
            guard let d else { return "Undated" }
            if cal.isDate(d, inSameDayAs: now) { return "Today" }
            if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day, days >= 0, days < 7 { return "This week" }
            if cal.isDate(d, equalTo: now, toGranularity: .month) { return "This month" }
            return month.string(from: d)
        }
        var out: [Section] = []
        for e in sorted {
            let t = bucket(e.d)
            if out.last?.title == t { out[out.count - 1].hits.append(e.h) } else { out.append(Section(title: t, hits: [e.h])) }
        }
        return out
    }

    /// The day a hit was made: the session folder's date ("2026-10-06-bookkeeping-agent"), else the
    /// file's own date.
    nonisolated static func day(of url: URL) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        for part in url.pathComponents.reversed() where part.count >= 10 {
            let head = String(part.prefix(10))
            if head.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, let d = f.date(from: head) { return d }
        }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// "23 results in all projects", "1 result in Weekly Challenge".
    nonisolated static func countLine(_ n: Int, project: String?) -> String {
        "\(n) \(n == 1 ? "result" : "results") in \(project ?? "all projects")"
    }

    /// The shape of a picture, in words (2026-10-28: a vertical edit showed cropped in a wide box).
    /// "Vertical 9:16 · 1080×1920", "Square 1:1 · 1080×1080", "Wide · 2000×900".
    nonisolated static func shapeLine(width w: Int, height h: Int) -> String {
        guard w > 0, h > 0 else { return "" }
        let r = Double(w) / Double(h)
        let known: [(Double, String)] = [(9.0 / 16, "Vertical 9:16"), (4.0 / 5, "Portrait 4:5"), (3.0 / 4, "Portrait 3:4"), (1, "Square 1:1"),
                                         (4.0 / 3, "4:3"), (16.0 / 9, "Wide 16:9"), (21.0 / 9, "Cinema 21:9")]
        let name = known.first { abs($0.0 - r) / $0.0 < 0.03 }?.1 ?? (r < 1 ? "Vertical" : "Wide")
        return "\(name) · \(w)×\(h)"
    }

    var model: ModelState = .missing
    var indexDone = 0
    var indexTotal = 0
    var indexing = false
    var indexedFiles = 0
    /// Opening ⌘K loads the model again if the helper let it go while idle, so the first
    /// search does not wait about 2 s for it.
    var shown = false { didSet { if shown, !oldValue, process != nil { send(["op": "warm"]) } } }

    // MARK: Model files

    struct ModelFile: Sendable { let path: String; let bytes: Int64; let sha: String }
    /// Pinned to one revision; each file must match its size and SHA-256.
    nonisolated static let repo = "Nurymanau/EmbeddingGemma-2-MLX-Swift"
    nonisolated static let revision = "06b4e075e6b3772e3c29df9f2a2ace7bd4950bdd"
    nonisolated static let files: [ModelFile] = [
        .init(path: "text-q8/model.safetensors", bytes: 288118885, sha: "eb8a067456a3cff750bebadc7b985420444e673508a2da5bcf56e726e52d62c9"),
        .init(path: "text-q8/config.json", bytes: 2359, sha: "e090bf087c627155c55b481fca9d216461bdaf44d5a980e018ed3deb92fc7664"),
        .init(path: "text-q8/tokenizer.json", bytes: 32170510, sha: "4d777ef5bdc1aa36227abdfb77c3e49e7b9c892d16e1b6bda41c393504828be4"),
        .init(path: "text-q8/tokenizer_config.json", bytes: 1599, sha: "17bd5d6e9364ca49a534e1502076593317c298d4a663623091ed45388f004874"),
        .init(path: "text-q8/config_sentence_transformers.json", bytes: 1565, sha: "031e56a498d33c349ab489a21885bcfe25b4fcba841149dc99e1e90d4a7c28f5"),
        .init(path: "text-q8/quantization.json", bytes: 16288, sha: "9de7e788a89f36a07387c9758dd187b596675bfe9e0dbf9e56c3a09f1f410965"),
        .init(path: "text-q8/manifest.json", bytes: 379, sha: "d9cdb30351293694b7343078970c72b3696eb12034ff06bff2af663fdc3c5cd8"),
        .init(path: "vision-q8/vision.safetensors", bytes: 193095171, sha: "9b18ee38272989696737fe3a0c4302dfa06f47cc37192b1b8f7583f8447da173"),
        .init(path: "vision-q8/config.json", bytes: 3453, sha: "6ece510cf4df3d5370011ea0e856486f971dbd8019f5587c6a059977d61571d4"),
        .init(path: "vision-q8/quantization.json", bytes: 11258, sha: "19c4f4d59a942f0829b4c5b6d8da12e24c5a5306434a22f0705e10ff2ced1186"),
        .init(path: "vision-q8/manifest.json", bytes: 380, sha: "db92014f981b36cde052bc4759929d343d30b22f7888c623375b50427ffa11a4"),
    ]
    nonisolated static var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    nonisolated static var modelsDir: URL {
        URL.applicationSupportDirectory.appending(path: "Takes/Models/embeddinggemma-2-q8")
    }
    nonisolated static var helper: URL? {
        Bundle.main.url(forAuxiliaryExecutable: "takes-embed").flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }
    /// All files present with the right size (the SHA-256 is checked once, when each file lands).
    nonisolated static var modelPresent: Bool {
        files.allSatisfy { f in
            let size = (try? FileManager.default.attributesOfItem(atPath: modelsDir.appending(path: f.path).path)[.size] as? Int64) ?? -1
            return size == f.bytes
        }
    }

    private var pausedByUser: Bool {
        get { UserDefaults.standard.bool(forKey: "searchModelPaused") }
        set { UserDefaults.standard.set(newValue, forKey: "searchModelPaused") }
    }

    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var constrained = false
    @ObservationIgnored private var online = true
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var fetcher: Fetcher?
    @ObservationIgnored private var started = false

    // MARK: Start

    /// At launch: the download (if needed) after a short wait, so it never slows the start.
    func start() {
        guard !started else { return }
        started = true
        guard Self.helper != nil else { model = .unsupported; return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            Task { @MainActor in
                let s = MediaSearch.shared
                s.constrained = path.isConstrained
                s.online = path.status == .satisfied
                s.resumeIfWaiting()
            }
        }
        m.start(queue: .global(qos: .utility))
        monitor = m
        if Self.modelPresent { model = .ready; startHelper(); return }
        if pausedByUser { model = .paused; return }
        Task {
            try? await Task.sleep(for: .seconds(20))
            self.download()
        }
    }

    private func resumeIfWaiting() {
        if case .waiting = model { download() }
        if constrained, case .downloading = model { fetcher?.cancel(); model = .waiting("Waiting: Low Data Mode is on.") }
    }

    func download() {
        guard Self.helper != nil, downloadTask == nil, !Self.modelPresent else {
            if Self.modelPresent, model != .ready { model = .ready; startHelper() }
            return
        }
        pausedByUser = false
        if constrained { model = .waiting("Waiting: Low Data Mode is on."); return }
        if !online { model = .waiting("Waiting for the internet."); return }
        model = .downloading(progressSoFar())
        downloadTask = Task {
            defer { downloadTask = nil }
            do {
                for f in Self.files { try await fetch(f) }
                model = .ready
                startHelper()
            } catch is CancellationError {
                // pause() or Low Data Mode set the state already.
            } catch {
                model = .failed(error.localizedDescription)
            }
        }
    }

    func pause() {
        pausedByUser = true
        downloadTask?.cancel()
        fetcher?.cancel()
        model = .paused
    }

    /// Deletes the model and the index. Search goes back to file names.
    func remove() {
        pause()
        stopHelper()
        try? FileManager.default.removeItem(at: Self.modelsDir)
        if let root = root { try? FileManager.default.removeItem(at: root.appending(path: "_library/search")) }
        indexedFiles = 0
        model = .paused
    }

    private func progressSoFar() -> Double {
        var have: Int64 = 0
        for f in Self.files {
            let dest = Self.modelsDir.appending(path: f.path)
            let fm = FileManager.default
            if let s = try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64 { have += s }
            else if let s = try? fm.attributesOfItem(atPath: dest.path + ".part")[.size] as? Int64 { have += s }
        }
        return Double(have) / Double(Self.totalBytes)
    }

    private func fetch(_ f: ModelFile) async throws {
        let dest = Self.modelsDir.appending(path: f.path)
        let fm = FileManager.default
        if (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64) == f.bytes { return }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = URL(fileURLWithPath: dest.path + ".part")
        let url = URL(string: "https://huggingface.co/\(Self.repo)/resolve/\(Self.revision)/\(f.path)")!
        let before = progressSoFar() * Double(Self.totalBytes) - Double((try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0)
        let fetcher = Fetcher(url: url, to: part) { [weak self] got in
            Task { @MainActor in
                guard let self, case .downloading = self.model else { return }
                self.model = .downloading(min(1, (before + Double(got)) / Double(Self.totalBytes)))
            }
        }
        self.fetcher = fetcher
        try await withTaskCancellationHandler { try await fetcher.run() } onCancel: { fetcher.cancel() }
        let size = (try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        guard size == f.bytes, try await Self.sha256(part) == f.sha else {
            try? fm.removeItem(at: part)
            throw NSError(domain: "Takes", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(f.path) did not match its checksum. Try again."])
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: part, to: dest)
    }

    nonisolated static func sha256(_ url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            var hasher = SHA256()
            while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    // MARK: Helper process

    @ObservationIgnored private var process: Process?
    /// The helper never quits on its own, so the updater skips it when it waits for child processes.
    var helperPID: Int32? { process?.processIdentifier }
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var waiting: [Int: CheckedContinuation<[[String: Any]], Never>] = [:]
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var helperRoot: URL?
    @ObservationIgnored private var timer: Timer?

    /// The library folder. Like Library.init: with no saved choice it is ~/Movies/Takes. Before
    /// (2026-10-06) only a saved choice counted, so on the default folder the helper never started
    /// and ⌘K found nothing.
    private var root: URL? {
        UserDefaults.standard.string(forKey: "root").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies/Takes")
    }

    func startHelper() {
        guard process == nil, let helper = Self.helper, let root else { return }
        let p = Process()
        p.executableURL = helper
        p.arguments = ["serve", "--models", Self.modelsDir.path, "--root", root.path]
        p.qualityOfService = .utility
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            Task { @MainActor in MediaSearch.shared.received(data) }
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                let s = MediaSearch.shared
                s.process = nil; s.input = nil; s.indexing = false
                for (_, c) in s.waiting { c.resume(returning: []) }
                s.waiting = [:]
            }
        }
        guard (try? p.run()) != nil else { return }
        process = p
        input = inp.fileHandleForWriting
        helperRoot = root
        send(["op": "index", "id": 0])
        // New takes and edits: look again every ten minutes. Unchanged files are skipped.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            Task { @MainActor in MediaSearch.shared.reindex() }
        }
    }

    func stopHelper() {
        timer?.invalidate(); timer = nil
        try? input?.close()   // the helper saves and quits when its input closes
        process = nil; input = nil; indexing = false
    }

    func reindex() {
        if let r = root, r != helperRoot { stopHelper(); startHelper(); return }
        guard process != nil, !indexing else { return }
        send(["op": "index", "id": 0])
    }

    private func send(_ msg: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: msg) else { return }
        d.append(0x0A)
        try? input?.write(contentsOf: d)
    }

    private func received(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let msg = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if msg["event"] as? String == "progress" {
                indexing = true
                indexDone = msg["done"] as? Int ?? 0
                indexTotal = msg["total"] as? Int ?? 0
            } else if let id = msg["id"] as? Int, let c = waiting.removeValue(forKey: id) {
                c.resume(returning: msg["results"] as? [[String: Any]] ?? [])
            } else if msg["indexed"] != nil {
                indexing = false
                indexedFiles = msg["files"] as? Int ?? indexedFiles
            }
        }
    }

    // MARK: Search

    func search(_ query: String, limit: Int = 40) async -> [Hit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        if model == .ready, process == nil { startHelper() }
        guard model == .ready, process != nil else { return await Self.byName(q, root: root, limit: limit) }
        let id = nextID
        nextID += 1
        let rows = await withCheckedContinuation { c in
            waiting[id] = c
            send(["op": "search", "id": id, "query": q, "limit": limit])
        }
        let hits = rows.compactMap { r -> Hit? in
            guard let p = r["path"] as? String else { return nil }
            return Hit(path: URL(fileURLWithPath: p), kind: r["kind"] as? String ?? "video",
                       start: r["start"] as? Double ?? 0, text: r["text"] as? String, rank: r["rank"] as? Double)
        }
        return hits.isEmpty ? await Self.byName(q, root: root, limit: limit) : hits
    }

    /// Sessions, projects and boards whose name has every word of the query. Names that start
    /// with the query come first.
    static func places(_ q: String, app: AppModel, limit: Int = 6) -> [Hit] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let lib = app.library
        var rows: [(Hit, String)] = []
        var boards: [(String, AppModel.Board)] = [("Styles", .styles), ("Plugins", .plugins)]
        if Features.socialBoards { boards = [("Performance", .performance), ("Comments", .comments)] + boards }
        boards += Plugins.boards.map { ($0.title, .plugin($0.id)) }
        for (t, b) in boards {
            rows.append((Hit(path: lib.root, kind: "board", start: 0, title: t, board: b), t))
        }
        for p in lib.projects {
            rows.append((Hit(path: p.url, kind: "project", start: 0, title: p.name), p.name))
            for s in lib.grouped[p.url] ?? [] {
                rows.append((Hit(path: s.url, kind: "session", start: 0, text: p.name, title: s.title), s.title))
            }
        }
        let found = rows.filter { _, name in let n = name.lowercased(); return words.allSatisfy(n.contains) }
        let lead = q.lowercased()
        return found.enumerated().sorted { a, b in
            let pa = a.element.1.lowercased().hasPrefix(lead), pb = b.element.1.lowercased().hasPrefix(lead)
            return pa != pb ? pa : a.offset < b.offset
        }.prefix(limit).map(\.element.0)
    }

    /// The plugins' commands (a mod's command()) whose title has every word of the query, for the Mac's
    /// panel only: the phone's search uses `places` and must not list them. ">" in front shows only
    /// commands, and alone it lists them all.
    @MainActor static func commands(_ q: String, app: AppModel) -> [Hit] {
        commands(q, from: Plugins.commands(app), root: app.library.root)
    }

    static func commands(_ q: String, from list: [PluginCommand], root: URL, limit: Int = 8) -> [Hit] {
        let arrow = q.hasPrefix(">")
        let words = q.drop { $0 == ">" }.lowercased().split(separator: " ").map(String.init)
        guard arrow || !words.isEmpty else { return [] }
        let found = list.filter { c in let t = c.title.lowercased(); return words.allSatisfy(t.contains) }
        return found.prefix(arrow ? found.count : limit).map { c in
            Hit(path: root, kind: "command", start: 0, text: c.keys.map { "\(c.owner) · \($0)" } ?? c.owner, title: c.title, command: c.id)
        }
    }

    /// Before the model is ready: file names, scripts and transcripts that contain every word.
    nonisolated static func byName(_ q: String, root: URL?, limit: Int) async -> [Hit] {
        guard let root else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let words = q.lowercased().split(separator: " ").map(String.init)
            let media: Set<String> = ["mov", "mp4", "m4v", "png", "jpg", "jpeg", "heic", "webp"]
            var hits: [Hit] = []
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
            while let url = walk.nextObject() as? URL {
                if hits.count >= limit { break }
                let name = url.lastPathComponent
                if ["history", "comments", "posts", "storyboard"].contains(name) { walk.skipDescendants(); continue }
                // A session's working folders (_edit/, _work/): renders and frozen sources, not results.
                if name.hasPrefix("_"), name != "_library" { walk.skipDescendants(); continue }
                let ext = url.pathExtension.lowercased()
                if media.contains(ext) {
                    let n = name.lowercased()
                    if words.allSatisfy(n.contains) {
                        hits.append(Hit(path: url, kind: ["png", "jpg", "jpeg", "heic", "webp"].contains(ext) ? "image" : "video", start: 0))
                    }
                } else if name == "script.md" || name.hasSuffix(".words.json") {
                    guard let text = try? String(contentsOf: url, encoding: .utf8).lowercased(), words.allSatisfy(text.contains) else { continue }
                    if name == "script.md" { hits.append(Hit(path: url, kind: "script", start: 0)); continue }
                    let stem = String(url.path.dropLast(".words.json".count))
                    if let v = ["mp4", "mov", "m4v"].map({ URL(fileURLWithPath: stem + "." + $0) })
                        .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                        hits.append(Hit(path: v, kind: "speech", start: 0))
                    }
                }
            }
            return hits
        }.value
    }

    /// One line for Settings and the search window.
    var statusLine: String {
        switch model {
        case .unsupported: return "Search by meaning is not in this build. File names still work."
        case .missing: return "The search model downloads after launch."
        case .waiting(let why): return why
        case .downloading(let p): return "Downloading the search model: \(Int(p * 100)) % of \(ByteCountFormatter.string(fromByteCount: Self.totalBytes, countStyle: .file))"
        case .paused: return "Paused. Search uses file names and transcripts."
        case .failed(let why): return "The download stopped: \(why)"
        case .ready:
            if indexing, indexTotal > 0 { return "Indexing your footage: \(indexDone) of \(indexTotal) files" }
            return indexedFiles > 0 ? "Ready. \(indexedFiles) files indexed." : "Ready."
        }
    }
}

/// One file over HTTP into `<file>.part`, continuing where an earlier try stopped.
final class Fetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let url: URL
    let to: URL
    let progress: @Sendable (Int64) -> Void
    private var handle: FileHandle?
    private var got: Int64 = 0
    private var session: URLSession?
    private var done: CheckedContinuation<Void, Error>?
    private let lock = NSLock()

    init(url: URL, to: URL, progress: @escaping @Sendable (Int64) -> Void) {
        self.url = url; self.to = to; self.progress = progress
    }

    func run() async throws {
        if !FileManager.default.fileExists(atPath: to.path) { FileManager.default.createFile(atPath: to.path, contents: nil) }
        let h = try FileHandle(forWritingTo: to)
        got = Int64(try h.seekToEnd())
        handle = h
        var req = URLRequest(url: url)
        if got > 0 { req.setValue("bytes=\(got)-", forHTTPHeaderField: "Range") }
        let config = URLSessionConfiguration.default
        config.allowsConstrainedNetworkAccess = false
        config.networkServiceType = .background
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.lock(); done = c; lock.unlock()
            s.dataTask(with: req).resume()
        }
    }

    func cancel() { session?.invalidateAndCancel() }

    private func finish(_ error: Error?) {
        lock.lock(); let c = done; done = nil; lock.unlock()
        try? handle?.close(); handle = nil
        session?.finishTasksAndInvalidate()
        if let error { c?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error) } else { c?.resume() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200, got > 0 {
            // The server sent the whole file: start the part over.
            try? handle?.truncate(atOffset: 0); got = 0
        }
        guard code == 200 || code == 206 else {
            completionHandler(.cancel)
            finish(NSError(domain: "Takes", code: code, userInfo: [NSLocalizedDescriptionKey: "Hugging Face answered \(code)."]))
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        try? handle?.write(contentsOf: data)
        got += Int64(data.count)
        progress(got)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error)
    }
}

// MARK: - ⌘K

/// One search for all of Takes (2026-10-06): sessions, projects and boards by name, then footage
/// by meaning. Pick a hit and it opens; a clip opens at its moment.
///
/// ⏎ shows all results (2026-10-27, design: https://claude.ai/artifact/QmdcZvAjLsi9XUeoVbhAu7,
/// boards D and H). The panel itself grows into the page: the field stays where it is, the
/// picked row stays picked, rows already there keep their place and the rest arrive under them,
/// and a preview of the picked hit opens on the right. Esc shrinks it back. ⌘⏎ opens the hit.
struct SearchPalette: View {
    @Environment(AppModel.self) private var app
    private var search = MediaSearch.shared
    @State private var query = ""
    @State private var hits: [MediaSearch.Hit] = []
    /// The picked hit by id, so it stays picked when the page opens or the sort changes.
    @State private var picked: String?
    @State private var busy = false
    @State private var filter: MediaSearch.Filter = .all
    @State private var project: URL?
    @State private var expanded = false
    @State private var sort: MediaSearch.Sort = .best
    /// The helper's hits for the last query. A chip or project only filters them again.
    @State private var found: (query: String, hits: [MediaSearch.Hit])?
    @FocusState private var focused: Bool
    /// The panel settles in when it opens (2026-10-08: results popped in all at once).
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filtered: Bool { filter != .all || project != nil }

    init(query: String = "", expanded: Bool = false) {
        _query = State(initialValue: query)
        _expanded = State(initialValue: expanded)
    }

    /// The rows as shown: by relevance, or in date groups when the page sorts by date.
    private var sections: [MediaSearch.Section] {
        MediaSearch.sections(hits, sort: expanded ? sort : .best)
    }
    private var order: [MediaSearch.Hit] { sections.flatMap(\.hits) }
    private var selected: Int { order.firstIndex { $0.id == picked } ?? 0 }
    private var current: MediaSearch.Hit? { order.indices.contains(selected) ? order[selected] : nil }

    /// The grow and the shrink: one soft move, no bounce. Reduce Motion only fades.
    private var grow: Animation { reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.46).speed(1 / Theme.pace) }

    var body: some View {
        if search.shown {
            ZStack(alignment: .top) {
                Color.black.opacity(expanded ? 0 : 0.28).ignoresSafeArea()
                    .onTapGesture { close() }
                // Mod sections (board search, 2026-11-11): one call per container, the same order as before.
                let ids = Self.sectionIDs(empty: hits.isEmpty, expanded: expanded, preview: current != nil)
                VStack(spacing: 0) {
                    BoardSections(board: "search", available: ids.top, snapshots: { snapshots }) { section($0) }
                    if hits.isEmpty {
                        BoardSections(board: "search", available: ids.body, snapshots: { snapshots }) { section($0) }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            BoardSections(board: "search", available: ids.body, snapshots: { snapshots }) { section($0) }
                        }
                        .frame(maxHeight: expanded ? .infinity : nil, alignment: .top)
                        .transition(.opacity)
                        if !ids.foot.isEmpty {
                            BoardSections(board: "search", available: ids.foot, snapshots: { snapshots }) { section($0) }
                        }
                    }
                }
                .frame(maxWidth: expanded ? .infinity : 680, maxHeight: expanded ? .infinity : nil, alignment: .top)
                // The page reaches up under the title bar, or the view behind shows there as a dark band (2026-10-28).
                .background(RoundedRectangle(cornerRadius: expanded ? 0 : 14).fill(Theme.paper).ignoresSafeArea(edges: expanded ? .top : []))
                .overlay(RoundedRectangle(cornerRadius: expanded ? 0 : 14).stroke(expanded ? .clear : Theme.border))
                .cardShadow(RoundedRectangle(cornerRadius: expanded ? 0 : 14), fill: Theme.paper, radius: expanded ? 0 : 30, y: expanded ? 0 : 12)
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.98, anchor: .top)
                .offset(y: appeared || reduceMotion ? 0 : -6)
                .padding(.top, expanded ? 0 : 90)
            }
            .onAppear {
                // Ask again once the panel is in the window: a request made while it is still being
                // inserted can fail, and the window then gives the keyboard to its first text field,
                // the sidebar's "Find a session" (2026-10-09, like the comment card on 2026-09-30).
                focused = true
                DispatchQueue.main.async { focused = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { focused = true }
                withAnimation(.smooth(duration: 0.22)) { appeared = true }
            }
            .onDisappear { appeared = false; expanded = false }
            .onKeyPress(.escape) {
                if expanded { withAnimation(grow) { expanded = false } } else { close() }
                return .handled
            }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.tab, phases: .down) { press in
                // Tab and ⇧Tab step through the chips.
                let all = MediaSearch.Filter.allCases
                let i = all.firstIndex(of: filter) ?? 0
                filter = all[(i + (press.modifiers.contains(.shift) ? all.count - 1 : 1)) % all.count]
                return .handled
            }
            .task(id: "\(query)|\(filter.rawValue)|\(project?.path ?? "")|\(expanded)") {
                // Names show at once; footage follows. A chip or project asks for more hits, then keeps its own.
                // The page shows more of them than the panel.
                let limit = expanded ? 200 : 40
                let keep = { (h: MediaSearch.Hit) in MediaSearch.keeps(h, filter, project: project) }
                // A mod's commands: here, not in `places`, which the phone's search reads too.
                let commands = filter == .all ? MediaSearch.commands(query, app: app) : []
                // ">" asks for commands only: no media search.
                if query.hasPrefix(">") { show(commands); return }
                let places = (filter == .all ? MediaSearch.places(query, app: app, limit: project == nil ? 6 : 40).filter(keep) : []) + commands
                if let found, found.query == query {
                    show(places + MediaSearch.relevant(found.hits.filter(keep)).prefix(limit))
                    return
                }
                show(places)
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                withAnimation(Theme.motion) { busy = true }
                let all = await search.search(query, limit: 400)
                guard !Task.isCancelled else { withAnimation(Theme.motion) { busy = false }; return }
                found = (query, all)
                show(places + MediaSearch.relevant(all.filter(keep)).prefix(limit))
            }
        }
    }

    /// The sections on screen, in Takes's order (2026-11-11): above the line, the results or the
    /// empty line, then the panel's foot. The preview shows on the page only.
    nonisolated static func sectionIDs(empty: Bool, expanded: Bool, preview: Bool) -> (top: [String], body: [String], foot: [String]) {
        (["search.field", "search.filters"],
         empty ? ["search.empty"] : ["search.results"] + (expanded && preview ? ["search.preview"] : []),
         empty || expanded ? [] : ["search.footer"])
    }

    private var emptyLine: String {
        query.isEmpty ? search.statusLine : (busy ? " " : filtered ? "Nothing found here. Pick All or All projects to search everything." : "Nothing found.")
    }

    private static func row(_ h: MediaSearch.Hit, root: URL) -> [String: Any] {
        ["id": h.id, "kind": h.kind, "title": h.title ?? NSNull(), "path": h.path.path, "start": h.start,
         "text": h.text ?? NSNull(), "place": h.title == nil ? SearchRow.place(h, root: root) : "",
         "board": h.board.map { "\($0)" } ?? NSNull()]
    }

    /// Only when a mod draws: values the panel already holds.
    private var snapshots: [String: [String: Any]] {
        let root = app.library.root
        let shown = sections
        let rows = shown.flatMap(\.hits)
        return [
            "search.field": ["query": query, "busy": busy, "expanded": expanded,
                             "count": MediaSearch.countLine(rows.count, project: project?.lastPathComponent)],
            "search.filters": ["filter": filter.rawValue, "filters": MediaSearch.Filter.allCases.map { ["id": $0.rawValue, "title": $0.title] },
                               "project": project?.path ?? NSNull(),
                               "projects": app.library.projects.map { ["name": $0.name, "path": $0.url.path] },
                               "sort": sort.rawValue, "expanded": expanded],
            "search.empty": ["line": emptyLine, "query": query, "busy": busy, "filtered": filtered, "status": search.statusLine],
            "search.results": ["rows": rows.prefix(50).map { Self.row($0, root: root) }, "count": rows.count,
                               "groups": shown.map { ["title": $0.title as Any? ?? NSNull(), "count": $0.hits.count] as [String: Any] },
                               "picked": current?.id as Any? ?? NSNull(), "sort": sort.rawValue, "expanded": expanded],
            "search.preview": ["hit": current.map { Self.row($0, root: root) } as Any? ?? NSNull(),
                               "moments": current.map { c in hits.filter { $0.path == c.path && $0.title == nil }.prefix(50).map { Self.row($0, root: root) } } ?? []],
            "search.footer": ["status": search.statusLine, "ready": search.model == .ready, "keys": ["↑↓ Move", "⌘⏎ Open", "⏎ See all results"]],
        ]
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "search.field": header
        case "search.filters":
            chips
            Rule()
        case "search.empty":
            Text(emptyLine)
                .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .transition(.opacity)
            if expanded { Spacer(minLength: 0) }
        case "search.results":
            list
                .frame(width: expanded ? 440 : nil)
        case "search.preview":
            if expanded, let current {
                Rule(vertical: true)
                SearchPreview(hit: current, root: app.library.root,
                              moments: hits.filter { $0.path == current.path && $0.title == nil }) { h in open(h) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 24)).animation(grow.delay(0.08)))
            }
        case "search.footer": footer
        default: EmptyView()
        }
    }

    /// The field. On the page, Back comes in on its left and the count on its right.
    private var header: some View {
        HStack(spacing: 10) {
            if expanded {
                Button { withAnimation(grow) { expanded = false } } label: {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.muted).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Back (Esc)")
                .transition(.opacity.combined(with: .offset(x: -8)).animation(grow.delay(0.12)))
            }
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
            TextField("Search sessions, boards and footage: \"hands typing\", \"walking outside\"", text: $query)
                .textFieldStyle(.plain)
                .font(Theme.sans(16))
                .focused($focused)
                .onSubmit { submit() }
                .frame(maxWidth: expanded ? 560 : .infinity)
            if busy { ProgressView().controlSize(.small).transition(.opacity) }
            if expanded {
                Text(MediaSearch.countLine(order.count, project: project?.lastPathComponent))
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                    .transition(.opacity.animation(grow.delay(0.2)))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16).frame(height: 52)
        .onKeyPress(.return, phases: .down) { press in
            // ⌘⏎ opens the picked hit from the panel, as ⏎ did before the page.
            guard press.modifiers.contains(.command) else { return .ignored }
            open(selected)
            return .handled
        }
    }

    /// The rows. On the page a click picks and a double click opens; in the panel a click opens.
    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            Text(title).font(Theme.sans(11.5, .semibold)).foregroundStyle(Theme.muted)
                                .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 2)
                                .transition(.opacity)
                        }
                        ForEach(section.hits) { h in
                            let i = order.firstIndex(of: h) ?? 0
                            SearchRow(hit: h, root: app.library.root, on: h.id == current?.id)
                                .onTapGesture(count: 2) { open(i) }
                                .onTapGesture { if expanded { picked = h.id } else { open(i) } }
                                .transition(arrive(i))
                        }
                    }
                }
                .padding(6)
            }
            .frame(height: expanded ? nil : min(440, hits.reduce(12) { $0 + SearchRow.height($1) }))
            .onChange(of: picked) { _, id in
                guard let id else { return }
                withAnimation(Theme.motion) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// Teaches the keys: ⏎ now shows everything, ⌘⏎ opens.
    private var footer: some View {
        HStack(spacing: 14) {
            if search.model != .ready {
                Text(search.statusLine).lineLimit(1)
            } else {
                Text("↑↓ Move")
                Text("⌘⏎ Open")
            }
            Spacer(minLength: 8)
            Button { submit() } label: {
                Text("See all results  ⏎").font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.hover))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(Theme.sans(11)).foregroundStyle(Theme.faint)
        .padding(.horizontal, 16).frame(height: 36)
        .overlay(alignment: .top) { Rule() }
        .transition(.opacity.animation(.easeOut(duration: 0.12)))
    }

    /// All · Takes · Edits · B-roll · Stills · Scripts, the project menu on the right, and on the page the sort.
    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(MediaSearch.Filter.allCases) { f in
                Button { filter = f } label: {
                    Text(f.title)
                        .font(Theme.sans(12, filter == f ? .medium : .regular))
                        .foregroundStyle(filter == f ? Theme.ink : Theme.muted)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(filter == f ? Theme.hover : .clear))
                        .overlay(Capsule().strokeBorder(filter == f ? Theme.border : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(f == .all ? "Everything (Tab steps through the kinds)" : "Only \(f.title.lowercased())")
            }
            Spacer(minLength: 8)
            let projects = app.library.projects
            TakesMenuButton {
                HStack(spacing: 4) {
                    Image(systemName: "folder").font(.system(size: 11))
                    Text(project?.lastPathComponent ?? "All projects").lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(Theme.sans(12)).foregroundStyle(project == nil ? Theme.muted : Theme.ink)
            } content: { [$project] in
                MenuButton("All projects", icon: "folder", checked: $project.wrappedValue == nil) { $project.wrappedValue = nil }
                MenuDivider()
                for p in projects {
                    MenuButton(p.name, checked: $project.wrappedValue == p.url) { $project.wrappedValue = p.url }
                }
            }
            .fixedSize()
            if expanded {
                TakesMenuButton {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 10))
                        Text(sort.title).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(Theme.sans(12)).foregroundStyle(sort == .best ? Theme.muted : Theme.ink)
                } content: { [$sort, grow] in
                    for s in MediaSearch.Sort.allCases {
                        MenuButton(s.title, checked: $sort.wrappedValue == s) { withAnimation(grow) { $sort.wrappedValue = s } }
                    }
                }
                .fixedSize()
                .transition(.opacity.animation(grow.delay(0.2)))
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    /// ⏎: in the panel, grow into the page; on the page, open the picked hit.
    private func submit() {
        if expanded { open(selected); return }
        guard !hits.isEmpty else { return }
        withAnimation(grow) { expanded = true }
    }

    private func move(_ by: Int) {
        let o = order
        guard !o.isEmpty else { return }
        picked = o[max(0, min(o.count - 1, selected + by))].id
    }

    /// New hits glide in: the panel grows to fit, rows that stay keep their place, new rows fade up
    /// one after another, and old ones fade out. The picked row stays picked while it is there.
    private func show(_ new: [MediaSearch.Hit]) {
        withAnimation(.smooth(duration: 0.28)) {
            if !new.contains(where: { $0.id == picked }) { picked = new.first?.id }
            hits = new; busy = false
        }
    }

    /// A new row fades in and rises 6 points, a few hundredths of a second after the row above it.
    /// On the page, the rows that were not in the panel arrive after the panel has grown.
    private func arrive(_ i: Int) -> AnyTransition {
        let delay = expanded ? 0.18 + Double(min(max(i - 6, 0), 12)) * 0.03 : Double(min(i, 8)) * 0.025
        return .asymmetric(
            insertion: (reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(y: 6)))
                .animation(.smooth(duration: 0.26).delay(delay)),
            removal: .opacity.animation(.easeOut(duration: 0.12)))
    }

    private func close() { search.shown = false; expanded = false }

    private func open(_ i: Int) {
        guard order.indices.contains(i) else { return }
        open(order[i])
    }

    private func open(_ h: MediaSearch.Hit) {
        close()
        if let id = h.command {
            Plugins.commands(app).first { $0.id == id }?.run()
        } else if let b = h.board {
            app.board = b
        } else if h.kind == "session" || h.kind == "project" {
            app.follow(h.path)
        } else if h.path.path.contains("/_library/broll/") {
            // Library b-roll has no session: it plays on the stage from the B-roll tab.
            SessionMode.set(.broll)
            app.jump(to: h.path, at: h.start)
        } else {
            app.open(h.path, at: h.kind == "video" || h.kind == "speech" ? h.start : nil)
        }
    }
}

struct SearchRow: View {
    let hit: MediaSearch.Hit
    let root: URL
    let on: Bool
    @State private var thumb: NSImage?

    static func height(_ h: MediaSearch.Hit) -> CGFloat { h.title != nil ? 40 : 68 }

    var body: some View {
        if let title = hit.title { named(title) } else { media }
    }

    /// A session, project or board: one line, no picture.
    private func named(_ title: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Theme.muted).frame(width: 22)
            Text(title).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            Text(hit.kind == "session" || hit.kind == "command" ? hit.text ?? "" : hit.kind == "project" ? "Project" : "Board")
                .font(Theme.sans(11.5)).foregroundStyle(Theme.faint).lineLimit(1)
        }
        .padding(.horizontal, 10).frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 9).fill(on ? Theme.hover : .clear))
        .animation(.easeOut(duration: 0.12), value: on)
        .contentShape(Rectangle())
    }

    private var media: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Theme.hover)
                if let thumb = thumb ?? Self.thumbs.object(forKey: hit.id as NSString) {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                } else {
                    Image(systemName: icon).foregroundStyle(Theme.faint)
                }
            }
            .frame(width: 88, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(hit.path.lastPathComponent).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                    if (hit.kind == "video" || hit.kind == "speech"), hit.start > 0 {
                        Text(Self.time(hit.start)).font(Theme.sans(11).monospacedDigit()).foregroundStyle(Theme.accentInk)
                    }
                }
                Text(place).font(Theme.sans(11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                if let t = hit.text {
                    Text("“\(t)”").font(Theme.sans(11.5)).foregroundStyle(Theme.faint).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9).fill(on ? Theme.hover : .clear))
        .animation(.easeOut(duration: 0.12), value: on)
        .contentShape(Rectangle())
        .task(id: hit.id) {
            // A cached picture shows at once; a new one fades in over the placeholder.
            let image = await Self.thumbnail(hit)
            withAnimation(.easeOut(duration: 0.2)) { thumb = image }
        }
    }

    private var icon: String {
        switch hit.kind {
        case "image": return "photo"
        case "speech": return "text.quote"
        case "script": return "doc.text"
        case "session": return "rectangle.stack"
        case "project": return "folder"
        case "board": return "square.grid.2x2"
        case "command": return "command"
        default: return "film"
        }
    }

    /// "Weekly Challenge › Sign in with ChatGPT › edits" or "B-roll › Desk work".
    private var place: String { Self.place(hit, root: root) }

    static func place(_ hit: MediaSearch.Hit, root: URL) -> String {
        let rel = hit.path.deletingLastPathComponent().path.replacingOccurrences(of: root.path + "/", with: "")
        let parts = rel.split(separator: "/").map(String.init)
        if parts.first == "_library" { return (["B-roll"] + parts.dropFirst(2).map { $0.replacingOccurrences(of: #"^\d+ "#, with: "", options: .regularExpression) }).joined(separator: " › ") }
        return parts.map { $0.replacingOccurrences(of: #"^\d{4}-\d{2}-\d{2}-"#, with: "", options: .regularExpression) }.joined(separator: " › ")
    }

    static func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    /// Pictures stay for the next keystroke, chip or query, so the list does not draw them again.
    nonisolated(unsafe) static let thumbs: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 400; return c }()

    static func thumbnail(_ hit: MediaSearch.Hit) async -> NSImage? {
        if let cached = thumbs.object(forKey: hit.id as NSString) { return cached }
        guard let image = await makeThumbnail(hit) else { return nil }
        thumbs.setObject(image, forKey: hit.id as NSString)
        return image
    }

    private static func makeThumbnail(_ hit: MediaSearch.Hit) async -> NSImage? {
        let ext = hit.path.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "heic", "webp"].contains(ext) {
            return await Task.detached { NSImage(contentsOf: hit.path) }.value
        }
        guard ["mov", "mp4", "m4v"].contains(ext) else { return nil }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: hit.path))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        guard let (cg, _) = try? await gen.image(at: CMTime(seconds: hit.start + (hit.kind == "video" ? 4 : 0.5), preferredTimescale: 600)) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: - Settings › Search

struct SearchPage: View {
    private var search = MediaSearch.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BoardSections(board: "settings.search", available: Self.sectionIDs, snapshots: { snapshots }) { section($0) }
            }
            .padding(.horizontal, 32).padding(.vertical, 28)
        }
    }

    /// Mod sections of Settings › Search (2026-11-11): the model card's buttons stay native.
    nonisolated static let sectionIDs = ["settings.search.heading", "settings.search.model", "settings.search.about"]

    private var snapshots: [String: [String: Any]] {
        var progress: Any = NSNull()
        if case .downloading(let p) = search.model { progress = p }
        return ["settings.search.heading": ["title": "Search", "keys": "⌘K"],
                "settings.search.model": ["title": title, "status": search.statusLine, "ready": search.model == .ready, "download": progress,
                                          "indexing": search.indexing, "index_done": search.indexDone, "index_total": search.indexTotal],
                "settings.search.about": ["title": "About the model"]]
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "settings.search.heading":
                VStack(alignment: .leading, spacing: 6) {
                    Text("Search").font(Theme.display(26)).foregroundStyle(Theme.ink)
                    Text("Press ⌘K and describe what you look for: \u{201C}hands typing\u{201D}, \u{201C}walking outside\u{201D}, \u{201C}where I talk about pricing\u{201D}. Takes finds clips by what they show, stills, and the words in transcripts and scripts. It runs on this Mac. Nothing leaves it.")
                        .font(Theme.sans(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
        case "settings.search.model":
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: icon).font(.system(size: 15)).foregroundStyle(search.model == .ready ? Theme.accent : Theme.muted)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink)
                            Text(search.statusLine).font(Theme.sans(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        buttons
                    }
                    if case .downloading(let p) = search.model { ProgressView(value: p).tint(Theme.accent) }
                    if search.model == .ready, search.indexing, search.indexTotal > 0 {
                        ProgressView(value: Double(search.indexDone), total: Double(search.indexTotal)).tint(Theme.accent)
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.paper))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.border))
        case "settings.search.about":
                VStack(alignment: .leading, spacing: 8) {
                    Text("About the model").font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink)
                    Text("EmbeddingGemma 2 by Google DeepMind (Apache 2.0), about 510 MB. Takes downloads it once in the background, never over Low Data Mode, and checks every file. The index of your library is a few MB in _library/search.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
        default: EmptyView()
        }
    }

    private var icon: String {
        switch search.model {
        case .ready: return "checkmark.circle.fill"
        case .downloading: return "arrow.down.circle"
        case .failed: return "exclamationmark.triangle"
        default: return "pause.circle"
        }
    }

    private var title: String {
        switch search.model {
        case .ready: return "Search by meaning is on"
        case .downloading: return "Getting the search model"
        case .unsupported: return "Not in this build"
        case .failed: return "The download stopped"
        default: return "Search by meaning is off"
        }
    }

    @ViewBuilder private var buttons: some View {
        switch search.model {
        case .downloading, .waiting: Button("Pause") { search.pause() }
        case .paused, .missing, .failed: Button("Download") { search.download() }
        case .ready:
            HStack {
                Button("Index Now") { search.reindex() }.disabled(search.indexing)
                Button("Remove") { search.remove() }
            }
        case .unsupported: EmptyView()
        }
    }
}
