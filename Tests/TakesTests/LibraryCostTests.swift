import Foundation
import Testing
@testable import Takes

@MainActor @Suite struct LibraryCostTests {
    private func fixture(projects: Int, sessions: Int) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        for p in 0..<projects {
            for i in 0..<sessions {
                let s = root.appending(path: "Project-\(p)/Session-\(i)")
                try FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
                let meta = SessionMeta(title: "Session \(i)", createdAt: Date(timeIntervalSince1970: Double(i)), named: true)
                try Store.encoder.encode(meta).write(to: s.appending(path: "session.json"))
            }
        }
        return root
    }

    @Test func switchingProjectsUsesTheSidebarSnapshot() throws {
        let root = try fixture(projects: 3, sessions: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library(root: root)
        let other = lib.projects[2].url
        let extra = other.appending(path: "new")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        lib.selectedProject = lib.projects[1].url
        #expect(lib.grouped[other]?.count == 1) // no unrelated disk scan on click
        lib.reload()
        #expect(lib.grouped[other]?.count == 2)
    }

    @Test func fileEventsStayLocalAndIdleChecksRecoverMissedEvents() throws {
        let root = try fixture(projects: 3, sessions: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library(root: root)
        let a = lib.projects[0].url, b = lib.projects[1].url
        lib.selectedProject = a
        let doc = try #require(lib.current)
        doc.lastEdit = Date()
        try "External edit".write(to: doc.url.appending(path: "script.md"), atomically: true, encoding: .utf8)
        for p in [a, b] { try FileManager.default.createDirectory(at: p.appending(path: "extra"), withIntermediateDirectories: true) }
        lib.reload(changed: [doc.url.path])
        #expect(lib.sessions.count == 2)
        #expect(lib.grouped[b]?.count == 1)
        #expect(doc.script != "External edit")
        doc.lastEdit = .distantPast
        lib.checkForMissedChanges()
        #expect(doc.script == "External edit")
        #expect(lib.grouped[b]?.count == 1)
        lib.checkForMissedChanges(now: .now + .seconds(301))
        #expect(lib.grouped[b]?.count == 2)
        let new = root.appending(path: "new project")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        lib.reload(changed: [new.path])
        #expect(lib.projects.count == 4)
        try FileManager.default.removeItem(at: a)
        lib.reload(changed: [a.path])
        #expect(lib.projects.count == 3)
        #expect(lib.current?.url != doc.url)
    }

    @Test func renamedSessionStaysOpenEvenWhenItIsNotFirst() throws {
        let root = try fixture(projects: 1, sessions: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library(root: root)
        let doc = try #require(lib.sessions.last)
        lib.select(doc.url)
        let project = doc.url.deletingLastPathComponent()
        let renamed = project.appending(path: "Renamed")
        try FileManager.default.moveItem(at: doc.url, to: renamed)
        lib.reload(changed: [project.path])
        #expect(lib.current?.url == Store.dir(renamed))
    }

    @Test func firstAssetOpenReturnsBeforeTheWalkAndSwitchesCleanly() async throws {
        let root = try fixture(projects: 1, sessions: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = (0...1).map { SessionDoc(url: root.appending(path: "Project-0/Session-\($0)")) }
        for (i, doc) in docs.enumerated() { try Data().write(to: doc.url.appending(path: "clip-\(i).mp4")) }
        let store = AssetStore()
        store.open(docs[0])
        #expect(store.assets.isEmpty)
        store.open(docs[1])
        #expect(store.assets.isEmpty)
        let deadline = ContinuousClock.now + .seconds(15)
        while store.assets.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(store.assets.map(\.name) == ["clip-1.mp4"])
        store.open(docs[0])
        #expect(!store.assets.contains { $0.name == "clip-1.mp4" })
        store.scan(docs[0])
        #expect(store.assets.map(\.name) == ["clip-0.mp4"])
    }

    @Test func performanceUsesTheSamePublishedPostsAsTheSidebar() throws {
        let root = try fixture(projects: 2, sessions: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let doc = try #require(library.current)
        doc.markPublished("LinkedIn", at: Date(timeIntervalSince1970: 12345))
        let board = PerfBoard()
        board.scanNow(root)
        #expect(board.items.count == 1)
        #expect(PerfBoard.published(library.grouped).isEmpty)
        library.reload(changed: [doc.url.path])
        #expect(PerfBoard.published(library.grouped) == board.items)
    }

    @Test func consecutivePostChangesKeepBothSessionsAndDropDeletedPosts() async throws {
        let root = try fixture(projects: 1, sessions: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appending(path: "Project-0/Session-0"), b = root.appending(path: "Project-0/Session-1")
        let c = root.appending(path: "Project-0/Session-2")
        for s in [a, b, c] { PostFile.write(.init(text: "Old", media: nil), to: s) }
        let queue = PostQueue()
        queue.scan(root)
        #expect(queue.posts.count == 3)
        try FileManager.default.removeItem(at: PostFile.url(a))
        queue.scanInBackground(root, changed: [a.appending(path: "posts").path])
        PostFile.write(.init(text: "Changed", media: nil), to: b)
        queue.scanInBackground(root, changed: [b.path])
        let expected = PostQueue.read(root)
        let deadline = ContinuousClock.now + .seconds(15)
        while queue.posts != expected && ContinuousClock.now < deadline { await Task.yield() }
        #expect(queue.posts == expected)
        #expect(queue.posts.count == 2)
    }

    // Opt in: compare the same 1,000 sessions and assets without touching a real library.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_LIBRARY_COST"] == "1"))
    func libraryCost() throws {
        let root = try fixture(projects: 20, sessions: 50)
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library(root: root)
        func time(_ name: String, _ count: Int, _ run: (Int) -> Void) {
            let start = ProcessInfo.processInfo.systemUptime, cpu = clock()
            for i in 0..<count { run(i) }
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000 / Double(count)
            let work = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC) / Double(count)
            print("LIBCOST \(name) mean ms \(ms) CPU ms \(work) n=\(count)")
        }
        time("full reload", 5) { _ in lib.reload() }
        let change = [lib.projects[0].url.appending(path: "Session-0").path]
        time("single project event", 12) { _ in lib.reload(changed: change) }
        time("idle check", 240) { _ in lib.checkForMissedChanges() }
        time("project switch", 12) { lib.selectedProject = lib.projects[($0 + 1) % 2].url }
        time("full post scan", 3) { _ in _ = PostQueue.read(root) }
        time("one post change", 12) { _ in _ = PostQueue.refresh([], sessions: [Store.dir(URL(fileURLWithPath: change[0]))]) }
        time("performance event", 3) { _ in _ = PerfBoard.published(lib.grouped) }
        time("transcript discovery", 3) { _ in _ = Transcripts.missing(in: root) }
        let doc = try #require(lib.current)
        for i in 0..<1000 { try Data().write(to: doc.url.appending(path: "asset-\(i).png")) }
        let store = AssetStore()
        time("first assets open, synchronous portion", 1) { _ in store.open(doc) }
        store.scan(doc)
        #expect(store.assets.count == 1000)
    }
}
