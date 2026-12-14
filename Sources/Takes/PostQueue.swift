import AppKit
import SwiftUI

// The posting plan: every post that is ready, scheduled or posted, with its time. The post tab's
// [schedule] button sets the time. Claude reads the same plan (MCP get_post_queue), schedules LinkedIn
// posts in the user's Chrome and X posts through Typefully, then records it (set_post_status, which can
// also bring the time it used).

struct QueuedPost: Identifiable, Equatable {
    let session: URL
    var platform: PostPlatform = .linkedin
    let project: String
    let title: String
    var content: PostFile.Content
    /// A session can have a LinkedIn and an X post: both are in the plan.
    var id: String { session.path + "#" + platform.rawValue }

    var firstLine: String {
        content.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}

@MainActor
final class PostQueue: ObservableObject {
    @Published private(set) var posts: [QueuedPost] = []
    private(set) var root: URL?
    /// A scan has ended, so `posts` is the plan on disk and not the empty start. Set after the list: one who
    /// hears `$posts` (it sends before the value is set) still reads false for the first scan's own list.
    private(set) var scanned = false

    /// Ready or scheduled, with no time yet.
    var unplanned: [QueuedPost] {
        posts.filter { $0.content.at == nil && [.ready, .scheduled].contains($0.content.status) }
    }
    var planned: [QueuedPost] { posts.filter { $0.content.at != nil && $0.content.status != .draft } }
    /// Posts still being written. They show under the ready ones and can be dragged in too.
    var drafts: [QueuedPost] { posts.filter { $0.content.status == .draft } }

    private var reading: Task<Void, Never>?
    private var pending: Set<URL> = []
    private var platforms: [PostPlatform] = []

    func scan(_ root: URL) {
        reading?.cancel(); reading = nil; pending = []
        self.root = root
        platforms = PostPlatform.shown
        apply(Self.read(root))
    }

    /// A session save changes only that session's posts. Carry unfinished changes into the
    /// next read, and never apply an old library's results after a switch or a manual edit.
    func scanInBackground(_ root: URL, changed paths: [String]? = nil) {
        let changes = paths.flatMap { Self.changedSessions($0, root: root) }
        let shown = PostPlatform.shown
        if self.root != root || platforms != shown { scanned = false }
        else if changes?.isEmpty == true { return }
        if scanned, let changes, reading == nil || !pending.isEmpty { pending.formUnion(changes) }
        else { pending = [] }
        reading?.cancel()
        self.root = root
        platforms = shown
        let sessions = pending, old = posts
        reading = Task.detached(priority: .utility) { [weak self] in
            let found = sessions.isEmpty ? Self.read(root) : Self.refresh(old, sessions: sessions)
            await MainActor.run { [weak self] in
                guard !Task.isCancelled, let self else { return }
                self.reading = nil; self.pending = []
                self.apply(found)
            }
        }
    }

    private func apply(_ found: [QueuedPost]) {
        var found = found
        Self.settle(&found)
        if found != posts { posts = found }
        scanned = true
    }

    nonisolated static func read(_ root: URL) -> [QueuedPost] {
        let fm = FileManager.default
        var found: [QueuedPost] = []
        let shown = PostPlatform.shown
        for project in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        where !project.lastPathComponent.hasPrefix("_") {
            for s in (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                if Task.isCancelled { return [] }
                append(s, platforms: shown, to: &found)
            }
        }
        return sorted(found)
    }

    nonisolated static func refresh(_ posts: [QueuedPost], sessions: Set<URL>) -> [QueuedPost] {
        var found = posts.filter { !sessions.contains($0.session) }
        let shown = PostPlatform.shown
        for s in sessions {
            if Task.isCancelled { return [] }
            append(s, platforms: shown, to: &found)
        }
        return sorted(found)
    }

    private nonisolated static func append(_ s: URL, platforms: [PostPlatform], to found: inout [QueuedPost]) {
        guard FileManager.default.fileExists(atPath: s.appending(path: "posts").path) else { return }
        var title: String?
        for p in platforms {
            guard let c = PostFile.read(s, p) else { continue }
            if title == nil { title = Self.title(s) }
            found.append(QueuedPost(session: Store.dir(s), platform: p, project: s.deletingLastPathComponent().lastPathComponent,
                                    title: title ?? s.lastPathComponent, content: c))
        }
    }

    private nonisolated static func sorted(_ found: [QueuedPost]) -> [QueuedPost] {
        // `at` parses a date each time it is read: once per post, not twice per comparison
        // (1.6 s of a 1.8 s scan at 1,000 sessions, 2026-10-11).
        return found.map { ($0, $0.content.at ?? .distantFuture) }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.title != b.0.title { return a.0.title < b.0.title }
                return a.0.session.path < b.0.session.path
            }
            .map(\.0)
    }

    /// Called every 15 s: a post whose time came goes from scheduled to posted.
    func settle() {
        var next = posts
        Self.settle(&next)
        if next != posts { posts = next }
    }

    /// A post scheduled on the platform goes out at its time, so once that passes it is posted and
    /// the session published (dated at that time; Claude adds the link and numbers later). Not one
    /// that changed since it was scheduled: the platform may still have the old time. Not one an
    /// autopost plugin sends: it marks that one posted itself, with the link, or failed.
    static func settle(_ list: inout [QueuedPost], now: Date = Date()) {
        let sends = Plugins.builtAutopost?.sends
        for i in list.indices {
            let c = list[i].content
            guard c.status == .scheduled, !c.needsUpdate, let at = c.at, at <= now, sends?(c) != true else { continue }
            let s = list[i].session, p = list[i].platform
            PostFile.update(s, p) { $0.status = .posted }
            SessionDoc(url: s).markPublished(p.name, at: at)
            list[i].content.status = .posted
        }
    }

    nonisolated static func title(_ session: URL) -> String {
        guard let data = try? Data(contentsOf: session.appending(path: "session.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = json["title"] as? String else { return session.lastPathComponent }
        return t
    }

    func update(_ session: URL, _ platform: PostPlatform = .linkedin, _ change: (inout PostFile.Content) -> Void) {
        PostFile.update(session, platform, change)
        guard let root else { return }
        if scanned, reading == nil, platforms == PostPlatform.shown,
           Store.libraryRoot(of: session).path == root.standardizedFileURL.path {
            apply(Self.refresh(posts, sessions: [Store.dir(session)]))
        } else {
            scan(root)
        }
    }

    func update(_ post: QueuedPost, _ change: (inout PostFile.Content) -> Void) {
        update(post.session, post.platform, change)
    }

    func post(_ id: QueuedPost.ID?) -> QueuedPost? { posts.first { $0.id == id } }

    /// FileWatch sends directories. A project change may be a session move: rebuild both sides.
    nonisolated static func changedSessions(_ paths: [String], root: URL) -> Set<URL>? {
        guard !paths.isEmpty else { return nil }
        var sessions = Set<URL>()
        for rel in FileWatch.relativeFolders(paths, root: root) {
            guard let project = rel.first else { return nil }
            if project.hasPrefix("_") || project.hasPrefix(".") { continue }
            guard let session = rel.dropFirst().first else { return nil }
            if session.hasPrefix(".") { continue }
            if rel.count == 2 || (rel.count == 3 && rel.last == "posts") {
                sessions.insert(root.standardizedFileURL.appending(path: "\(project)/\(session)", directoryHint: .isDirectory))
            }
        }
        return sessions
    }
}

extension PostFile {
    /// "Thu, Oct 1, 9:00 AM PDT", in the post's own time zone.
    static func label(_ date: Date, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.timeZone = zone
        f.dateFormat = "EEE, MMM d, h:mm a zzz"
        return f.string(from: date)
    }

    /// The same wall-clock time in another zone: 9:00 in LA becomes 9:00 in Berlin.
    static func moved(_ date: Date, from: TimeZone, to: TimeZone) -> Date {
        var a = Calendar(identifier: .gregorian); a.timeZone = from
        var b = Calendar(identifier: .gregorian); b.timeZone = to
        let parts = a.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return b.date(from: parts) ?? date
    }

    /// Time zones to pick from: yours first, then the usual ones.
    static func zones(with extra: TimeZone? = nil) -> [TimeZone] {
        let ids = [TimeZone.current.identifier, extra?.identifier].compactMap { $0 } + [
            "America/Los_Angeles", "America/Denver", "America/Chicago", "America/New_York", "America/Sao_Paulo",
            "Europe/London", "Europe/Berlin", "Europe/Istanbul", "Asia/Dubai", "Asia/Kolkata", "Asia/Singapore",
            "Asia/Tokyo", "Australia/Sydney", "UTC"]
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.compactMap(TimeZone.init(identifier:))
    }

    static func zoneName(_ z: TimeZone) -> String {
        let city = z.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? z.identifier
        return "\(city) (\(z.abbreviation() ?? ""))"
    }
}
