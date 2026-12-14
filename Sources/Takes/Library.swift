import AppKit
import AVFoundation
import CryptoKit
import Foundation

// On disk, everything is plain folders so Claude (or Finder) can read and write it:
//
//   <root>/<Project>/<yyyy-MM-dd-slug>/
//       script.md                 the script (the source of truth; Claude can drop one here)
//       session.json              title + list of takes
//       SESSION.md                human/Claude-readable summary, regenerated on every change
//       take-01-camera.mov        or take-01-<name>-camera.mov once the take is named
//       take-01-screen.mov
//       stills/ edits/ assets/    frames, edited videos, dropped files (see Assets.swift)
//
// The MCP server (mcp/takes_mcp.py) writes the same format. Keep the two in sync.

enum TakeKind: String, Codable { case camera, screen }

struct Take: Codable, Identifiable, Hashable {
    var number: Int
    var kind: TakeKind
    var file: String
    var startedAt: Date
    var duration: Double?
    var keeper: Bool = false
    var name: String?
    var script: String?  // variant read in this take; nil = main script
    var hook: String?    // the hook (from hooks.json) that opened the script in this take
    var shot: String?    // the storyboard shot (its id) this take films
    var id: String { file }
}

struct SessionMeta: Codable, Equatable {
    var title: String
    var createdAt: Date
    var named: Bool = false  // false until AI or a human gave it a real title
    var takes: [Take] = []
    var favorite: String?  // favorite script draft: "main" or a variant slug
    var order: [Int]?  // take numbers in the order the user dragged them; nil = newest first
    var published: [Post]?  // where the video is live (Publish.swift); nil = not published
    var style: String?  // the style this video uses (StyleLibrary.swift); nil = its project's
    var archived: Bool?  // out of the way: in the closed group at the bottom (phone swipe, sidebar menu)
    var opens: [String: String]?  // first open: {"tab": "assets", "file": "edits/x.mp4"} (SessionView.read)
    var id: String?  // 12 hex characters that stay on a rename or move (Store.derivedID); nil = not stored yet

    /// Three-way merge for `SessionDoc.save` when session.json changed on disk: a field (or a take's
    /// field) this doc changed since `base` comes from `mine`, every other one from `disk`. Takes match
    /// by number and kind; a take added on either side stays, one removed on either side goes.
    /// Works on the JSON, so a new field needs nothing here.
    static func merge(base: SessionMeta, mine: SessionMeta, disk: SessionMeta) -> SessionMeta {
        func json(_ m: SessionMeta) -> [String: Any] {
            (try? Store.encoder.encode(m)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        }
        func same(_ a: Any?, _ b: Any?) -> Bool {
            switch (a, b) {
            case (nil, nil): true
            case let (a?, b?): (a as AnyObject).isEqual(b)
            default: false
            }
        }
        func fields(_ b: [String: Any], _ m: [String: Any], _ d: [String: Any]) -> [String: Any] {
            var out = d
            for k in Set(b.keys).union(m.keys) where !same(b[k], m[k]) { out[k] = m[k] }
            return out
        }
        func takes(_ j: [String: Any]) -> [[String: Any]] { j["takes"] as? [[String: Any]] ?? [] }
        func key(_ t: [String: Any]) -> String { "\(t["number"] ?? "")-\(t["kind"] ?? "")" }
        let b = json(base), m = json(mine), d = json(disk)
        let baseTakes = Dictionary(takes(b).map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        let diskTakes = Dictionary(takes(d).map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        var out = fields(b, m, d)
        var list: [[String: Any]] = []
        for t in takes(m) {
            guard let bt = baseTakes[key(t)] else { list.append(t); continue }  // added here
            if let dt = diskTakes[key(t)] { list.append(fields(bt, t, dt)) }  // else removed on disk
        }
        let mineKeys = Set(takes(m).map(key))
        list += takes(d).filter { baseTakes[key($0)] == nil && !mineKeys.contains(key($0)) }  // added on disk
        out["takes"] = list
        guard let data = try? JSONSerialization.data(withJSONObject: out),
              let merged = try? Store.decoder.decode(SessionMeta.self, from: data) else { return mine }
        return merged
    }
}

struct Project: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct SessionSummary: Identifiable, Hashable {
    let url: URL
    let title: String
    let createdAt: Date
    let takeCount: Int
    var posts: [Post] = []  // where it is published; empty = not published
    var published: Bool { !posts.isEmpty }
    var archived = false
    /// Published or archived: in the closed group at the bottom of its project.
    var done: Bool { published || archived }
    var id: URL { url }
}

enum Store {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static func readMeta(_ session: URL) -> SessionMeta? {
        guard let data = try? Data(contentsOf: session.appending(path: "session.json")) else { return nil }
        return try? decoder.decode(SessionMeta.self, from: data)
    }

    /// One spelling per folder. Directory listings end in "/", appending(path:) does not, and URL ==
    /// treats the two as different, which dropped a new session from the selection.
    static func dir(_ url: URL) -> URL {
        URL(filePath: url.standardizedFileURL.path(percentEncoded: false), directoryHint: .isDirectory)
    }

    // MARK: Manual order
    // Projects and sessions keep their dragged order in a hidden `.order.json` (folder names) inside
    // the parent folder. Folders missing from the file keep the default sort.

    static func readOrder(_ dir: URL) -> [String] {
        guard let data = try? Data(contentsOf: dir.appending(path: ".order.json")) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    static func writeOrder(_ names: [String], in dir: URL) {
        try? JSONEncoder().encode(names).write(to: dir.appending(path: ".order.json"))
    }

    /// Saved order first; items not in it go before (`newFirst`) or after, in their default order.
    static func arrange<T>(_ items: [T], saved: [String], name: (T) -> String, newFirst: Bool) -> [T] {
        guard !saved.isEmpty else { return items }
        let rank = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let known = items.filter { rank[name($0)] != nil }.sorted { rank[name($0)]! < rank[name($1)]! }
        let fresh = items.filter { rank[name($0)] == nil }
        return newFirst ? fresh + known : known + fresh
    }

    /// Moves `item` to the slot of `target`.
    static func move<T: Equatable>(_ list: inout [T], _ item: T, to target: T) {
        guard let i = list.firstIndex(of: item), let j = list.firstIndex(of: target), i != j else { return }
        list.move(fromOffsets: IndexSet(integer: i), toOffset: j > i ? j + 1 : j)
    }

    static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: Session id and old paths (2026-10-11, same files as mcp/takes_mcp.py)
    // session.json "id": sha1 of createdAt (as session.json spells it) and the folder's inode, 12 hex
    // characters. The inode stays on a rename and on a move inside the volume, so the app and the server
    // get the same id for an old session without a write. Once written, the stored id wins.
    // <root>/.moves.json: {"<old Project/folder>": "<new Project/folder>"}, one entry per folder move,
    // so an agent that still has an old path finds the session.

    static let movesFile = ".moves.json"
    static let movesMax = 500

    /// "2026-10-11T08:02:00Z": how session.json spells createdAt.
    static func isoString(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    static func derivedID(_ session: URL, createdAt: String? = nil) -> String? {
        var created = createdAt
        if created == nil, let data = try? Data(contentsOf: session.appending(path: "session.json")),
           let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            created = d["createdAt"] as? String
        }
        if created == nil, let born = try? session.resourceValues(forKeys: [.creationDateKey]).creationDate {
            created = isoString(born)
        }
        guard let created, let attrs = try? FileManager.default.attributesOfItem(atPath: session.path),
              let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        let hex = Insecure.SHA1.hash(data: Data("\(created):\(inode)".utf8)).map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(12))
    }

    /// The stored id, else the derived one.
    static func sessionID(_ session: URL) -> String? { readMeta(session)?.id ?? derivedID(session) }

    /// "Project/folder" of a session folder.
    static func relative(_ session: URL) -> String {
        let u = session.standardizedFileURL
        return u.deletingLastPathComponent().lastPathComponent + "/" + u.lastPathComponent
    }

    static func libraryRoot(of session: URL) -> URL {
        session.standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Nil when the file exists but does not read: then nothing writes over it.
    static func readMoves(_ root: URL) -> [String: String]? {
        let file = root.appending(path: movesFile)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
    }

    /// Moves a session folder and notes the move, so the old path still finds it.
    @discardableResult
    static func moveSession(from old: URL, to new: URL) -> Bool {
        guard (try? FileManager.default.moveItem(at: old, to: new)) != nil else { return false }
        recordMove(from: old, to: new)
        return true
    }

    /// A move back to a name that is a key removes that key first, so no loop forms (A → B → A).
    static func recordMove(from old: URL, to new: URL) {
        let root = libraryRoot(of: new)
        let a = relative(old), b = relative(new)
        guard a != b, var d = readMoves(root) else { return }
        d[b] = nil
        d[a] = b
        while d.count > movesMax, let k = d.keys.sorted().first { d[k] = nil }
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: root.appending(path: movesFile), options: .atomic)
        planFollowMove(root, a, b)
    }

    /// A Plan board card follows its session to the new folder (a card on the old path showed no
    /// picture after a move, 2026-10-11). One card per session: a card already on `b` wins.
    static func planFollowMove(_ root: URL, _ a: String, _ b: String) {
        let file = root.appending(path: "_library/plan.json")
        guard let data = try? Data(contentsOf: file),
              var d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let videos = d["videos"] as? [[String: Any]],
              videos.contains(where: { $0["session"] as? String == a }) else { return }
        let hasB = videos.contains { $0["session"] as? String == b }
        d["videos"] = videos.compactMap { v -> [String: Any]? in
            guard v["session"] as? String == a else { return v }
            if hasB { return nil }
            var v = v
            v["session"] = b
            return v
        }
        guard let out = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? out.write(to: file, options: .atomic)
    }

    /// The folder an old path moved to (up to 20 steps), or nil.
    static func followMoves(_ path: URL) -> URL? {
        let root = libraryRoot(of: path)
        guard let moves = readMoves(root) else { return nil }
        var rel = relative(path), seen = Set<String>()
        for _ in 0..<20 {
            guard let next = moves[rel], seen.insert(rel).inserted else { return nil }
            rel = next
            let u = root.appending(path: rel, directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// An old name of another session that still exists: a new folder must not take it. A name that
    /// leads to session `id` itself (rename back, Undo Rename) or to nothing (trashed) is free.
    static func movedAway(_ path: URL, for id: String?) -> Bool {
        guard let to = followMoves(path) else { return false }
        return sessionID(to) != id
    }

    // MARK: Recording marker
    // <root>/.recording holds the app's pid while a take records: the server's word finder waits for it.

    static func markRecording(_ root: URL, _ on: Bool) {
        let file = root.appending(path: ".recording")
        if on {
            try? String(ProcessInfo.processInfo.processIdentifier).write(to: file, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// The session that is open in the detail pane.
@MainActor
@Observable
final class SessionDoc {
    private(set) var url: URL
    var meta: SessionMeta {
        didSet {
            if meta.takes != oldValue.takes || meta.order != oldValue.order { takeRevision &+= 1 }
            onMeta?(meta)
        }
    }
    private(set) var takeRevision: UInt64 = 0
    /// Called after each change of `meta` (the sound effects follow it).
    @ObservationIgnored var onMeta: ((SessionMeta) -> Void)?
    var script: String {
        didSet {
            if script != oldValue && !loadingFromDisk {
                lastEdit = Date(); dirtyDrafts.insert("main"); scriptUnsaved = true; scheduleScriptSave()
            }
        }
    }
    var variants: [Variant] = []
    var activeDraft = "main"
    var historyCount = 0
    @ObservationIgnored var onScriptSettled: (() -> Void)?
    @ObservationIgnored var variantSaveTask: Task<Void, Never>?
    @ObservationIgnored var lastSnapshotAt: [String: Date] = [:]
    @ObservationIgnored var dirtyDrafts: Set<String> = []
    /// Text of the newest snapshot per draft, so a snapshot does not re-read all of history/.
    @ObservationIgnored var lastSnapshotText: [String: String] = [:]
    /// File names and dates in variants/ and history/ at the last read. Unchanged → skip the rescan.
    @ObservationIgnored var variantsStamp: [String: Date]?
    @ObservationIgnored var historyStamp: Date?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var lastEdit = Date.distantPast
    /// The script was edited here and not written yet. Closing the session writes it only then:
    /// a write on every switch made an empty script.md in sessions without one, and could put
    /// back an older script over an edit from the chat or an editor (2026-10-06).
    @ObservationIgnored var scriptUnsaved = false
    @ObservationIgnored var variantUnsaved: Set<String> = []
    @ObservationIgnored private var metaStamp: Date?
    /// session.json as this doc last read or wrote it: what `save` merges against.
    @ObservationIgnored private var diskMeta: SessionMeta?
    @ObservationIgnored private var scriptStamp: Date?
    @ObservationIgnored private(set) var scriptReloadPending = false
    @ObservationIgnored private var loadingFromDisk = false

    init(url: URL) {
        let url = Store.dir(url)
        self.url = url
        diskMeta = Store.readMeta(url)
        var m = diskMeta ?? SessionMeta(
            title: Self.titleFromFolder(url.lastPathComponent),
            createdAt: (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date(), named: true)
        // The same id the server derives; saved with the next save, never written on open.
        if m.id == nil { m.id = Store.derivedID(url) }
        meta = m
        script = (try? String(contentsOf: url.appending(path: "script.md"), encoding: .utf8)) ?? ""
        metaStamp = Store.modified(url.appending(path: "session.json"))
        scriptStamp = Store.modified(url.appending(path: "script.md"))
        // Reads the variants once (it read them twice on every session switch).
        reloadVariantsFromDisk()
    }

    var projectName: String { url.deletingLastPathComponent().lastPathComponent }
    var nextTakeNumber: Int { (meta.takes.map(\.number).max() ?? 0) + 1 }

    var takeGroups: [(number: Int, takes: [Take])] {
        Dictionary(grouping: meta.takes, by: \.number)
            .map { ($0.key, $0.value.sorted { $0.kind.rawValue < $1.kind.rawValue }) }
            .sorted { $0.0 > $1.0 }
            .reorderedBy(meta.order)
    }

    /// Drag a take group to the slot of another.
    func moveTake(_ number: Int, to target: Int) {
        var numbers = takeGroups.map(\.number)
        Store.move(&numbers, number, to: target)
        meta.order = numbers
        save()
    }

    func fileURL(_ take: Take) -> URL { url.appending(path: take.file) }

    func save() {
        let file = url.appending(path: "session.json")
        // Claude's MCP wrote session.json since this doc read it (set_post_status action=published, update_take action=keeper, …), and
        // reload() skips the open session while recording. Put this doc's changes on that copy, or
        // the write drops the MCP's change for good.
        if Store.modified(file) != metaStamp, let base = diskMeta, let disk = Store.readMeta(url) {
            let merged = SessionMeta.merge(base: base, mine: meta, disk: disk)
            if merged != meta { meta = merged }
        }
        try? Store.encoder.encode(meta).write(to: file, options: .atomic)
        try? manifest().write(to: url.appending(path: "SESSION.md"), atomically: true, encoding: .utf8)
        // A fresh URL: `file` keeps the time it read before the write (URL caches resource values).
        metaStamp = Store.modified(url.appending(path: "session.json"))
        diskMeta = meta
    }

    func flushScript() {
        saveTask?.cancel()
        writeScript()
    }

    /// The write without the cancel: the autosave task calls it, and cancelling itself skipped the
    /// snapshot and `onScriptSettled` after every pause in typing.
    private func writeScript() {
        try? script.write(to: url.appending(path: "script.md"), atomically: true, encoding: .utf8)
        scriptUnsaved = false
        scriptStamp = Store.modified(url.appending(path: "script.md"))
    }

    /// Writes the script only if it was edited here since the last write; drops a pending save either way.
    func flushScriptIfEdited() {
        if scriptUnsaved { flushScript() } else { saveTask?.cancel() }
    }

    /// Pick up edits made outside the app (Claude via MCP, or an editor). Returns false if the folder is gone.
    func reloadFromDiskIfChanged(forceMeta: Bool = false) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let ms = Store.modified(url.appending(path: "session.json"))
        if forceMeta || ms != metaStamp, var m = Store.readMeta(url) {
            diskMeta = m
            if m.id == nil { m.id = meta.id }
            // The same content again (Claude's MCP writes it often) redraws nothing.
            if m != meta { meta = m }
            metaStamp = ms
        }
        let ss = Store.modified(url.appending(path: "script.md"))
        scriptReloadPending = ss != scriptStamp && ss != nil
        if scriptReloadPending, Date().timeIntervalSince(lastEdit) > 5, saveTask == nil || saveTask!.isCancelled,
           let s = try? String(contentsOf: url.appending(path: "script.md"), encoding: .utf8) {
            loadingFromDisk = true
            script = s
            loadingFromDisk = false
            scriptStamp = ss
            scriptReloadPending = false
        }
        reloadVariantsFromDisk()
        return true
    }

    private func scheduleScriptSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            self.writeScript()
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self.saveTask = nil
            self.autoSnapshotIfDue("main")
            self.onScriptSettled?()
        }
    }

    func addTakes(_ takes: [Take], prepare: Bool = true) {
        meta.takes.append(contentsOf: takes)
        save()
        guard prepare else { return }
        for t in Transcripts.voiceTakes(takes) {
            Transcripts.shared.add(fileURL(t))
            // Word times on the video clock for the cut (faster-whisper): a job in the Jobs row.
            _ = Voice.launcher(["--prepare", url.path, String(t.number)])
        }
    }

    /// A take just recorded for a storyboard shot: named after the shot ("Hook 1: I do my
    /// bookkeeping", file take-03-hook-1-i-do-my-bookkeeping-camera.mov), then Gemini finds its
    /// best cut. Nothing to organise by hand.
    func fileShotTake(_ number: Int) {
        guard let id = meta.takes.first(where: { $0.number == number })?.shot,
              let name = Storyboard.read(url)?.takeName(for: id) else { return }
        renameTake(number, to: name)
        TakeCut.start(url, take: number)
    }

    /// Files take `number` under a storyboard shot, or under none.
    func link(take number: Int, to shot: String?) {
        for i in meta.takes.indices where meta.takes[i].number == number { meta.takes[i].shot = shot }
        save()
    }

    func toggleKeeper(_ number: Int) {
        let on = !(meta.takes.first { $0.number == number }?.keeper ?? false)
        for i in meta.takes.indices where meta.takes[i].number == number { meta.takes[i].keeper = on }
        save()
    }

    /// The final check and write run together on the main actor, where this document serializes
    /// library writes. Read the disk copy too: the watcher may not have seen a replace or rename.
    func withCurrentTake(_ identity: TakeRowIdentity, revision: UInt64, requireAllFiles: Bool = false,
                         _ change: () -> Void) -> Bool {
        guard takeRevision == revision, identity.matches(meta.takes),
              let disk = Store.readMeta(url), identity.matches(disk.takes, onDisk: true),
              !requireAllFiles || identity.files.allSatisfy({
                  FileManager.default.fileExists(atPath: url.appending(path: $0.file).path)
              }) else {
            _ = reloadFromDiskIfChanged(forceMeta: true)
            return false
        }
        change()
        return true
    }

    func trashTake(_ identity: TakeRowIdentity, revision: UInt64,
                   move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Set<URL> {
        var moved = Set<URL>()
        _ = withCurrentTake(identity, revision: revision, requireAllFiles: true) {
            for take in meta.takes where take.number == identity.number {
                let file = fileURL(take)
                do { try move(file) } catch { continue }
                moved.insert(file)
                try? move(Transcript.file(for: file))
                try? move(CursorLog.file(for: file))
            }
            if !moved.isEmpty {
                meta.takes.removeAll { $0.number == identity.number && moved.contains(fileURL($0)) }
                save()
            }
        }
        return moved
    }

    func trashTake(_ number: Int) {
        for t in meta.takes where t.number == number {
            try? FileManager.default.trashItem(at: fileURL(t), resultingItemURL: nil)
            try? FileManager.default.trashItem(at: Transcript.file(for: fileURL(t)), resultingItemURL: nil)
            try? FileManager.default.trashItem(at: CursorLog.file(for: fileURL(t)), resultingItemURL: nil)
        }
        meta.takes.removeAll { $0.number == number }
        save()
    }

    /// Names a take and renames its files to take-NN-<slug>-<kind>.mov. Empty name resets it.
    func renameTake(_ number: Int, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = Library.slug(clean)
        for i in meta.takes.indices where meta.takes[i].number == number {
            let t = meta.takes[i]
            let ext = URL(fileURLWithPath: t.file).pathExtension
            let newFile = Self.takeFile(number: number, slug: slug, kind: t.kind, ext: ext.isEmpty ? "mov" : ext.lowercased())
            if newFile != t.file,
               (try? FileManager.default.moveItem(at: fileURL(t), to: url.appending(path: newFile))) != nil {
                // The transcript and the cursor log keep the video's name.
                try? FileManager.default.moveItem(at: Transcript.file(for: fileURL(t)),
                                                  to: Transcript.file(for: url.appending(path: newFile)))
                try? FileManager.default.moveItem(at: CursorLog.file(for: fileURL(t)),
                                                  to: CursorLog.file(for: url.appending(path: newFile)))
                meta.takes[i].file = newFile
            }
            meta.takes[i].name = clean.isEmpty ? nil : clean
        }
        save()
    }

    /// Keeps the name while you type. The files get it later, from `renameTake`.
    func nameTake(_ number: Int, _ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = false
        for i in meta.takes.indices where meta.takes[i].number == number && (meta.takes[i].name ?? "") != clean {
            meta.takes[i].name = clean.isEmpty ? nil : clean
            changed = true
        }
        if changed { save() }
    }

    static func takeFile(number: Int, slug: String, kind: TakeKind, ext: String = "mov") -> String {
        let nn = String(format: "%02d", number)
        return slug.isEmpty ? "take-\(nn)-\(kind.rawValue).\(ext)" : "take-\(nn)-\(slug)-\(kind.rawValue).\(ext)"
    }

    /// Renames the folder to `<date>-<slug>`. Never call while recording.
    func rename(to title: String, named: Bool = true) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        flushScript()
        meta.title = clean
        meta.named = named
        let date = Self.dayFormatter.string(from: meta.createdAt)
        let parent = url.deletingLastPathComponent()
        var target = Store.dir(parent.appending(path: "\(date)-\(Library.slug(clean))"))
        var n = 2
        if meta.id == nil { meta.id = Store.derivedID(url) }
        while target != url && (FileManager.default.fileExists(atPath: target.path) || Store.movedAway(target, for: meta.id)) {
            target = Store.dir(parent.appending(path: "\(date)-\(Library.slug(clean))-\(n)")); n += 1
        }
        if target != url, Store.moveSession(from: url, to: target) {
            let old = url.lastPathComponent
            let order = Store.readOrder(parent)
            if order.contains(old) {
                Store.writeOrder(order.map { $0 == old ? target.lastPathComponent : $0 }, in: parent)
            }
            url = target
        }
        save()
    }

    private func manifest() -> String {
        var s = "# \(meta.title)\n\n"
        s += "Project: \(projectName)  \nCreated: \(Self.dayFormatter.string(from: meta.createdAt))  \n"
        s += "Folder: `\(url.path)`\n"
        if let posts = meta.published, !posts.isEmpty {
            s += "Published: " + posts.map { p in
                "\(p.label) (\(Self.dayFormatter.string(from: p.at)))" + (p.url.map { " \($0)" } ?? "")
            }.joined(separator: ", ") + "\n"
        }
        s += "\n"
        s += "## Takes\n\n"
        if meta.takes.isEmpty {
            s += "_No takes yet._\n"
        } else {
            s += "Camera files carry the mic audio. Screen files carry the mic too, for syncing by waveform. "
            s += "`screen offset` is how many seconds after the camera file the screen file starts.\n\n"
            s += "| Take | Name | Keeper | Camera | Screen | Length | Screen offset |\n|---|---|---|---|---|---|---|\n"
            for g in takeGroups.reversed() {
                let cam = g.takes.first { $0.kind == .camera }
                let scr = g.takes.first { $0.kind == .screen }
                let len = (cam ?? scr)?.duration.map(Self.clock) ?? "?"
                var offset = "–"
                if let c = cam, let sc = scr {
                    offset = String(format: "%+.2fs", sc.startedAt.timeIntervalSince(c.startedAt))
                }
                let name = g.takes.first?.name ?? ""
                s += "| \(g.number) | \(name) | \(g.takes.first?.keeper == true ? "★" : "") | \(cam.map { "`\($0.file)`" } ?? "–") | \(scr.map { "`\($0.file)`" } ?? "–") | \(len) | \(offset) |\n"
            }
        }
        s += "\n## Script\n\nSee `script.md`.\n"
        return s
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func titleFromFolder(_ name: String) -> String {
        var n = name
        if n.count > 11, dayFormatter.date(from: String(n.prefix(10))) != nil { n = String(n.dropFirst(11)) }
        return n.replacingOccurrences(of: "-", with: " ")
    }
}

@MainActor
@Observable
final class Library {
    private(set) var root: URL { didSet { onRoot?(root) } }
    /// Called when the library moves to another folder (the file watch follows it).
    @ObservationIgnored var onRoot: ((URL) -> Void)?
    var projects: [Project] = []
    /// The sessions of the selected project: the one the open session is in.
    var sessions: [SessionSummary] = []
    /// The sessions of every project, for the sidebar's sections (2026-10-02).
    var grouped: [URL: [SessionSummary]] = [:]
    private var projectSelection: URL?
    var selectedProject: URL? {
        get { projectSelection }
        set {
            guard canChangeSelection, newValue != projectSelection else { return }
            projectSelection = newValue
            if remembersProject { UserDefaults.standard.set(newValue?.lastPathComponent, forKey: "project") }
            // Every project is already in the sidebar. A click must not scan the disk again.
            sessions = newValue.flatMap { grouped[$0] } ?? []
            if !keepSelection { selectedSessions = sessions.first.map { [$0.url] } ?? [] }
        }
    }
    /// Set while `select(_:)` changes the project: the session it picks opens, not the first one.
    @ObservationIgnored private var keepSelection = false
    /// One selected → it opens in the detail pane. Several → the detail pane shows bulk actions.
    private var sessionSelection: Set<URL> = []
    var selectedSessions: Set<URL> {
        get { sessionSelection }
        set {
            guard canChangeSelection else { return }
            let clean = Set(newValue.map(Store.dir))
            guard clean != sessionSelection else { return }
            sessionSelection = clean
            Perf.mark("session")
            openSelected()
        }
    }
    private(set) var current: SessionDoc?
    @ObservationIgnored var onOpen: ((SessionDoc) -> Void)?
    /// A new, empty session (after onOpen).
    @ObservationIgnored var onCreate: ((SessionDoc) -> Void)?
    @ObservationIgnored var isRecording = false
    private struct CaptureTarget {
        let doc: SessionDoc?
        let project: URL?
        var number: Int?
    }
    /// Set from Record intent through device cleanup, including warmup and cancellation.
    @ObservationIgnored private var capture: CaptureTarget?
    @ObservationIgnored private var makingCaptureSession = false
    private var canChangeSelection: Bool { capture == nil || makingCaptureSession }
    private let remembersProject: Bool

    init(root explicitRoot: URL? = nil, startAtHome: Bool = false) {
        remembersProject = explicitRoot == nil
        let saved = UserDefaults.standard.string(forKey: "root")
        root = explicitRoot ?? saved.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies/Takes")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
        // Launch needs the project's sidebar, not a document or chat for its first row.
        keepSelection = startAtHome
        defer { keepSelection = false }
        if let last = UserDefaults.standard.string(forKey: "project"),
           let p = projects.first(where: { $0.name == last }) {
            selectedProject = p.url
        } else {
            selectedProject = projects.first?.url
        }
    }

    func setRoot(_ url: URL) {
        guard capture == nil else { return }
        UserDefaults.standard.set(url.path, forKey: "root")
        summaries.removeAll()
        root = url
        selectedProject = nil
        reload()
        selectedProject = projects.first?.url
    }

    /// Rescan disk. Claude may have added projects, sessions, or scripts via the MCP server.
    /// nil: the root itself changed. An empty set: only render files or other unrelated changes.
    nonisolated static func changedProjects(_ paths: [String], root: URL) -> Set<String>? {
        guard !paths.isEmpty else { return nil }
        var names = Set<String>()
        for parts in FileWatch.relativeFolders(paths, root: root) {
            guard let first = parts.first else { return nil }
            if first.hasPrefix("_") || first.hasPrefix(".") { continue }
            if parts.count <= 2 || parts[2] == "variants" || parts[2] == "history" { names.insert(String(first)) }
        }
        return names
    }

    func reload(changed paths: [String]) {
        guard let names = Self.changedProjects(paths, root: root) else { reload(); return }
        guard !names.isEmpty else { return }
        let affected = projects.filter { names.contains($0.name) }
        guard affected.count == names.count, affected.allSatisfy({ FileManager.default.fileExists(atPath: $0.url.path) })
        else { reload(); return }
        for p in affected {
            let fresh = list(p.url)
            if fresh != grouped[p.url] { grouped[p.url] = fresh }
        }
        if let p = selectedProject, names.contains(p.lastPathComponent) {
            let mine = grouped[p] ?? []
            if mine != sessions { sessions = mine }
            reconcileSelection()
        }
    }

    @ObservationIgnored private var lastFullScan = ContinuousClock.now

    func checkForMissedChanges(now: ContinuousClock.Instant = .now) {
        if now - lastFullScan >= .seconds(300) { reload() }
        else if let doc = current, doc.scriptReloadPending, !doc.reloadFromDiskIfChanged() { reload() }
    }

    func reload() {
        lastFullScan = .now
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let fresh = dirs.filter { $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix("_") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map(Project.init)
        let arranged = Store.arrange(fresh, saved: Store.readOrder(root), name: \.name, newFirst: false)
        if arranged != projects { projects = arranged }
        loadSessions()
        if let p = selectedProject, !projects.contains(where: { $0.url == p }) {
            selectedProject = projects.first?.url
        }
        reconcileSelection()
    }

    private func reconcileSelection() {
        // Check for a rename before dropping the vanished URL (which closes the document).
        if let doc = current, capture == nil, !isRecording, !doc.reloadFromDiskIfChanged() {
            // Gone: most often Claude renamed it (update_session moves the folder). Stay on it.
            let renamed = sessions.first { $0.createdAt == doc.meta.createdAt && $0.title == doc.meta.title }
                ?? sessions.first { $0.createdAt == doc.meta.createdAt }
            selectedSessions = (renamed ?? sessions.first).map { [$0.url] } ?? []
        } else if !selectedSessions.isEmpty {
            let live = Set(sessions.map(\.url))
            if !selectedSessions.isSubset(of: live) { selectedSessions = selectedSessions.intersection(live) }
        }
    }

    @ObservationIgnored private var summaries: [URL: (stamp: Date, summary: SessionSummary)] = [:]

    func loadSessions() {
        var all: [URL: [SessionSummary]] = [:]
        for p in projects { all[p.url] = list(p.url) }
        if all != grouped { grouped = all }
        let mine = selectedProject.flatMap { all[$0] } ?? []
        if mine != sessions { sessions = mine }
    }

    /// One project's sessions, newest first, in the user's dragged order; published ones last.
    private func list(_ p: URL) -> [SessionSummary] {
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: p, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let fresh = dirs.filter { $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix("_") }.map(Store.dir).map { url in
            // Each reload read and decoded every session.json of the project. Read only the ones
            // whose date changed since the last time (2026-10-01).
            let stamp = Store.modified(url.appending(path: "session.json"))
            if let stamp, let hit = summaries[url], hit.stamp == stamp { return hit.summary }
            if let m = Store.readMeta(url) {
                let s = SessionSummary(url: url, title: m.title, createdAt: m.createdAt,
                                       takeCount: Set(m.takes.map(\.number)).count,
                                       posts: m.published ?? [], archived: m.archived == true)
                if let stamp { summaries[url] = (stamp, s) }
                return s
            }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            return SessionSummary(url: url, title: SessionDoc.titleFromFolder(url.lastPathComponent),
                                  createdAt: created, takeCount: 0)
        }
        .sorted { $0.createdAt > $1.createdAt }
        // Published and archived sessions go below the others, in their own group of the sidebar.
        let saved = Store.arrange(fresh, saved: Store.readOrder(p), name: \.url.lastPathComponent, newFirst: true)
        return saved.filter { !$0.done } + saved.filter(\.done)
    }

    /// The project folder a session is in, as `projects` holds it.
    func project(of session: URL) -> URL? {
        let dir = session.deletingLastPathComponent().standardizedFileURL.path
        return projects.first { $0.url.standardizedFileURL.path == dir }?.url
    }

    /// Opens a session of any project: its project becomes the selected one.
    func select(_ session: URL) {
        guard canChangeSelection else { return }
        if let p = project(of: session), p != selectedProject {
            keepSelection = true
            selectedProject = p
            keepSelection = false
        }
        selectedSessions = [Store.dir(session)]
    }

    func moveProject(_ url: URL, to target: URL) {
        guard let a = projects.first(where: { $0.url == url }),
              let b = projects.first(where: { $0.url == target }) else { return }
        Store.move(&projects, a, to: b)
        Store.writeOrder(projects.map(\.name), in: root)
    }

    func moveSession(_ url: URL, to target: URL) {
        guard let p = selectedProject,
              let a = sessions.first(where: { $0.url == url }),
              let b = sessions.first(where: { $0.url == target }) else { return }
        Store.move(&sessions, a, to: b)
        grouped[p] = sessions
        Store.writeOrder(sessions.map(\.url.lastPathComponent), in: p)
    }

    private func openSelected() {
        guard selectedSessions.count == 1, let url = selectedSessions.first else {
            current?.close()
            current = nil
            return
        }
        if current?.url == url { return }
        var doc: SessionDoc!
        Perf.spans("session open", [
            ("close", { self.current?.close() }),
            ("doc", { doc = SessionDoc(url: url) }),
            ("show", { self.current = doc; self.onOpen?(doc) }),
        ])
    }

    @discardableResult
    func createProject(_ name: String) -> URL? {
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return nil }
        let url = root.appending(path: clean)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        reload()
        // The list's own URL (a folder URL, with the slash): `url` never equals it, so the new
        // project showed no sessions until the next rescan (2026-10-06, a new user's first video).
        let made = projects.first { $0.name == clean }?.url ?? url
        selectedProject = made
        return made
    }

    /// New session in the selected project, or in `project` (creates an "Inbox" project if there
    /// is none). No dialog.
    @discardableResult
    func createSession(in project: URL? = nil) -> SessionDoc? {
        guard capture == nil else { return nil }
        return makeSession(in: project)
    }

    private func makeSession(in project: URL?) -> SessionDoc? {
        if let project, project != selectedProject {
            keepSelection = true
            selectedProject = project
            keepSelection = false
        }
        if selectedProject == nil { createProject("Inbox") }
        guard let p = selectedProject else { return nil }
        let now = Date()
        let date = SessionDoc.dayFormatter.string(from: now)
        var url = p.appending(path: "\(date)-untitled")
        var n = 2
        // A name another session moved away from stays its old path: skip it.
        while FileManager.default.fileExists(atPath: url.path) || Store.movedAway(url, for: nil) {
            url = p.appending(path: "\(date)-untitled-\(n)"); n += 1
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let doc = SessionDoc(url: url)
        doc.meta = SessionMeta(title: "Untitled", createdAt: now, named: false)
        doc.meta.id = Store.derivedID(url, createdAt: Store.isoString(now))
        doc.save()
        loadSessions()
        current?.close()
        current = doc
        selectedSessions = [url]
        onOpen?(doc)
        onCreate?(doc)
        return doc
    }

    /// A session from words picked in a browser (the extension's "Record in Takes", takes://new):
    /// in Inbox, titled after the page, the words as its script. It never opens the session or
    /// changes the selection: any web page can open a takes:// link, so this only ever adds one.
    @discardableResult
    func addSession(script: String, title: String) -> URL? {
        let words = String(script.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20_000))
        guard !words.isEmpty else { return nil }
        let name = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let project = root.appending(path: "Inbox")
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let now = Date()
        let base = "\(SessionDoc.dayFormatter.string(from: now))-\(Self.slug(name).isEmpty ? "untitled" : Self.slug(name))"
        var url = project.appending(path: base)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = project.appending(path: "\(base)-\(n)"); n += 1
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let doc = SessionDoc(url: url)
        doc.meta = SessionMeta(title: name.isEmpty ? "Untitled" : name, createdAt: now, named: !name.isEmpty)
        doc.save()
        try? (words + "\n").write(to: url.appending(path: "script.md"), atomically: true, encoding: .utf8)
        reload()
        return url
    }

    func renameSession(_ doc: SessionDoc, to title: String, named: Bool = true) {
        guard !isCapturing(session: doc.url) else { return }
        doc.rename(to: title, named: named)
        loadSessions()
        if current === doc { selectedSessions = [doc.url] }
    }

    // MARK: Bulk actions

    func trashSessions(_ urls: Set<URL>) {
        guard !urls.contains(where: { isCapturing(session: $0) }) else { return }
        if let c = current, urls.contains(c.url) { current = nil }
        for u in urls { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        loadSessions()
        selectedSessions = sessions.first.map { [$0.url] } ?? []
    }

    func setArchived(_ urls: Set<URL>, _ on: Bool) {
        for u in urls {
            let doc = current?.url == u ? current! : SessionDoc(url: u)
            doc.meta.archived = on ? true : nil
            doc.save()
        }
        loadSessions()
    }

    func moveSessions(_ urls: Set<URL>, to project: URL) {
        guard !urls.contains(where: { isCapturing(session: $0) }) else { return }
        if let c = current, urls.contains(c.url) { c.close(); current = nil }
        for u in urls where u.deletingLastPathComponent() != project {
            let id = Store.sessionID(u)
            var target = project.appending(path: u.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) || Store.movedAway(target, for: id) {
                target = project.appending(path: "\(u.lastPathComponent)-\(n)"); n += 1
            }
            Store.moveSession(from: u, to: target)
        }
        loadSessions()
        selectedSessions = []
    }

    /// Moves every take that is not starred to the Trash, in each session.
    @discardableResult
    func trashNonKeepers(_ urls: Set<URL>) -> Int {
        var count = 0
        for u in urls {
            let doc = current?.url == u ? current! : SessionDoc(url: u)
            let losers = Set(doc.meta.takes.filter { !$0.keeper }.map(\.number))
            for n in losers { doc.trashTake(n) }
            count += losers.count
        }
        loadSessions()
        return count
    }

    /// Renames a project folder. Nil when the name is empty or taken.
    @discardableResult
    func renameProject(_ url: URL, to name: String) -> URL? {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.hasPrefix("."), !clean.hasPrefix("_"),
              !isRecording, !isCapturing(in: url) else { return nil }
        guard clean != url.lastPathComponent else { return url }
        let target = url.deletingLastPathComponent().appending(path: clean)
        // Only a change of case may point at the same folder.
        guard !FileManager.default.fileExists(atPath: target.path)
                || clean.lowercased() == url.lastPathComponent.lowercased() else { return nil }
        let open = current.flatMap { c in c.url.deletingLastPathComponent().standardizedFileURL == url.standardizedFileURL
            ? c.url.lastPathComponent : nil }
        if open != nil { current?.close(); current = nil }
        do { try FileManager.default.moveItem(at: url, to: target) } catch { return nil }
        let order = Store.readOrder(root)
        if !order.isEmpty { Store.writeOrder(order.map { $0 == url.lastPathComponent ? clean : $0 }, in: root) }
        let wasSelected = selectedProject == url
        // The old folder is gone: reload must not open the first session of another project.
        keepSelection = wasSelected
        reload()
        keepSelection = false
        let moved = projects.first { $0.name == clean }?.url ?? target
        if let open { select(moved.appending(path: open)) } else if wasSelected { selectedProject = moved }
        return moved
    }

    nonisolated static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    func pinCapture() {
        capture = CaptureTarget(doc: current, project: current?.url.deletingLastPathComponent() ?? selectedProject)
    }

    func sessionForCapture() -> SessionDoc? {
        guard let target = capture else { return nil }
        if let doc = target.doc { return doc }
        // An empty library opens its first session for Record. Other entries still honor the pin.
        makingCaptureSession = true
        defer { makingCaptureSession = false }
        guard let doc = makeSession(in: target.project) else { return nil }
        capture = CaptureTarget(doc: doc, project: doc.url.deletingLastPathComponent())
        return doc
    }

    /// Start over keeps the same number. Incoming phone takes must skip it while the
    /// Mac's files are still in their private recording folder.
    func reserveTakeNumber(for doc: SessionDoc) -> Int {
        let number = capture?.number ?? doc.nextTakeNumber
        capture?.number = number
        return number
    }

    func numberForImportedTake(in doc: SessionDoc) -> Int {
        let next = doc.nextTakeNumber
        if isCapturing(session: doc.url), next == capture?.number { return next + 1 }
        return next
    }

    func unpinCapture() { capture = nil }

    func isCapturing(session: URL) -> Bool {
        capture?.doc?.url.standardizedFileURL.path == session.standardizedFileURL.path
    }

    func isCapturing(in project: URL) -> Bool {
        capture?.project?.standardizedFileURL.path == project.standardizedFileURL.path
    }

    func trashProject(_ url: URL, move: (URL) throws -> Void = Library.moveToTrash) {
        guard !isCapturing(in: url) else { return }
        if let c = current, c.url.deletingLastPathComponent() == url { current = nil }
        try? move(url)
        reload()
        if selectedProject == url { selectedProject = projects.first?.url }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.revealSoon([url]) }
    func reveal(_ urls: Set<URL>) { NSWorkspace.shared.revealSoon(Array(urls)) }

    static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let parts = folded.split { !$0.isLetter && !$0.isNumber }
        return String(parts.joined(separator: "-").prefix(60))
    }
}

extension Array where Element == (number: Int, takes: [Take]) {
    /// Numbers in `order` keep that order. New numbers (not in it) go first, newest first.
    func reorderedBy(_ order: [Int]?) -> Self {
        guard let order else { return self }
        return Store.arrange(self, saved: order.map(String.init), name: { String($0.number) }, newFirst: true)
    }
}

/// Opening a link or a file in another app can take seconds while Launch Services and the other
/// app wake up. The plain NSWorkspace calls wait for that on the main thread, and Takes froze for
/// 1.5–4 s on "Open post" (2026-10-06). These return at once.
extension NSApplication {
    /// The click that ends now is the first of its run, not the second click of a double-click.
    var firstClick: Bool { (currentEvent?.clickCount ?? 1) <= 1 }
}

extension NSWorkspace {
    func openSoon(_ url: URL) {
        open(url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    func revealSoon(_ urls: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}
