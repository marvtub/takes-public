import Foundation

/// The demo session (2026-10-09, after Ben's and Haneen's first tries: nobody saw what Takes makes
/// until the user showed them). "Start here / Your first video" is a finished example by a made-up
/// creator, a kebab-shop owner: takes, the storyboard, the edit, a fixed comment and the posts.
/// Just Ask ships its own sample (2026-12-12). Download the full session only on request,
/// from Help › Add the Demo Session or the script assistant. Offline, the script still works.
@MainActor @Observable
final class Demo {
    static let shared = Demo()
    nonisolated static let project = "Start here"
    static let folder = "2026-10-08-your-first-video"
    static let title = "Your first video"
    /// The pack. TAKES_DEMO_URL (a file:// URL too) stands in for it, to try a new pack first.
    static var pack: URL = ProcessInfo.processInfo.environment["TAKES_DEMO_URL"].flatMap(URL.init(string:))
        ?? URL(string: "https://github.com/\(Updater.releaseRepo)/releases/latest/download/takes-demo.zip")!
    /// The script of the video, for the session without the download.
    static let script = """
        This app records the take, and an agent does the edit.

        You are reading this script on the teleprompter. It scrolls as you talk. Press R to record a take. Read it out loud once, right now.

        It's easy, no?

        Every take is kept. Star the best one, and that is your keeper. The agent edits the keeper.

        Then ask in the chat: cut the silences, add captions in my style, make a vertical version. Each edit is a new version, so you never lose one.

        Comment on any frame of an edit. The agent fixes it, and keeps the fix as a rule for your next video.

        When the edit is done, the post is waiting under it. Change one line, and schedule it.

        """

    private(set) var working = false
    @ObservationIgnored private var task: Task<URL?, Never>?

    /// Adds the demo, or finds it, and opens it.
    /// The session's folder, or nil when even the script-only session could not be made.
    @discardableResult
    func add(_ library: Library) async -> URL? {
        let url: URL?
        if let task {
            url = await task.value
        } else {
            let t = Task { await self.fetch(library) }
            task = t
            working = true
            url = await t.value
            working = false
            task = nil
        }
        guard let url else { return nil }
        library.reload()
        library.select(url)
        return url
    }

    private func fetch(_ library: Library) async -> URL? {
        let project = library.root.appending(path: Self.project)
        let there = project.appending(path: Self.folder)
        if FileManager.default.fileExists(atPath: there.appending(path: "session.json").path) { return there }
        if let zip = try? await Self.download(Self.pack) {
            defer { try? FileManager.default.removeItem(at: zip) }
            if let url = try? await Task.detached { try Self.install(zip: zip, into: project) }.value {
                SessionDoc(url: url).save()  // SESSION.md names this Mac's folder
                return url
            }
        }
        return try? Self.scriptOnly(into: project)
    }

    nonisolated static func download(_ from: URL) async throws -> URL {
        let (file, response) = try await URLSession.shared.download(from: from)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        let zip = FileManager.default.temporaryDirectory.appending(path: "takes-demo-\(UUID().uuidString).zip")
        try FileManager.default.moveItem(at: file, to: zip)
        return zip
    }

    /// Unpacks the zip next to the project and moves its one session in. A folder already there
    /// stays: the demo then gets the next free name.
    nonisolated static func install(zip: URL, into project: URL) throws -> URL {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appending(path: "takes-demo-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, tmp.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let session = try fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)
                .first(where: { fm.fileExists(atPath: $0.appending(path: "session.json").path) })
        else { throw CocoaError(.fileReadCorruptFile) }
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        let to = free(project.appending(path: session.lastPathComponent))
        try fm.moveItem(at: session, to: to)
        return to
    }

    /// No download: the session with its script, ready to record.
    static func scriptOnly(into project: URL) throws -> URL {
        let url = free(project.appending(path: folder))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try script.write(to: url.appending(path: "script.md"), atomically: true, encoding: .utf8)
        let doc = SessionDoc(url: url)
        doc.meta = SessionMeta(title: title, createdAt: Date(), named: true)
        doc.save()
        return url
    }

    nonisolated private static func free(_ url: URL) -> URL {
        var to = url, n = 2
        while FileManager.default.fileExists(atPath: to.path) {
            to = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent)-\(n)"); n += 1
        }
        return to
    }
}
