import Foundation
import Testing
@testable import Takes

/// Projects are sections of the sidebar (2026-10-02): every project's sessions load, a click opens
/// a session of any project, and a project can be renamed.
@MainActor
@Suite struct SidebarTests {
    private func library() throws -> (Library, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "takes-sidebar-\(UUID().uuidString)")
        for (p, s) in [("Alpha", "2026-10-01-one"), ("Alpha", "2026-10-02-two"), ("Beta", "2026-10-02-three")] {
            let url = root.appending(path: p).appending(path: s)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let doc = SessionDoc(url: url)
            doc.meta = SessionMeta(title: s, createdAt: Date(), named: true)
            doc.save()
        }
        let lib = Library()
        lib.setRoot(root)
        return (lib, root)
    }

    @Test func everyProjectLoads() throws {
        let (lib, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(lib.projects.map(\.name) == ["Alpha", "Beta"])
        #expect(lib.grouped.values.map(\.count).sorted() == [1, 2])
    }

    @Test func aClickOpensASessionOfAnotherProject() throws {
        let (lib, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let beta = try #require(lib.projects.first { $0.name == "Beta" })
        let three = try #require(lib.grouped[beta.url]?.first)
        lib.select(three.url)
        #expect(lib.selectedProject == beta.url)
        #expect(lib.selectedSessions == [three.url])
        #expect(lib.current?.url == three.url)
    }

    @Test func renameMovesTheFolderAndKeepsTheOpenSession() throws {
        let (lib, root) = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = try #require(lib.projects.first { $0.name == "Alpha" })
        let two = try #require(lib.grouped[alpha.url]?.first { $0.url.lastPathComponent == "2026-10-02-two" })
        lib.select(two.url)
        let moved = try #require(lib.renameProject(alpha.url, to: "Gamma"))
        #expect(moved.lastPathComponent == "Gamma")
        #expect(lib.projects.map(\.name) == ["Beta", "Gamma"])
        #expect(lib.current?.url.lastPathComponent == "2026-10-02-two")
        #expect(lib.selectedProject == moved)
        // A taken name is refused.
        #expect(lib.renameProject(moved, to: "Beta") == nil)
    }
}

/// Which file changes rescan the library (2026-10-03): not renders, stills or `_library`.
@Suite struct LibraryChangeTests {
    let root = URL(fileURLWithPath: "/lib")

    @Test func sessionAndProjectFoldersCount() {
        #expect(Library.changedProjects([], root: root) == nil)
        #expect(Library.changedProjects(["/lib/Inbox/", "/lib/"], root: root) == nil)
        #expect(Library.changedProjects(["/lib/Inbox/"], root: root) == ["Inbox"])
        #expect(Library.changedProjects(["/lib/Inbox/2026-10-03-x/"], root: root) == ["Inbox"])
        #expect(Library.changedProjects(["/lib/Inbox/x/variants/", "/lib/Two/x/history", "/lib/Other/y/edits"], root: root) == ["Inbox", "Two"])
    }

    @Test func assetFoldersAndLibraryDoNot() {
        let ignored = ["/lib/Inbox/2026-10-03-x/edits/", "/lib/Inbox/2026-10-03-x/storyboard/",
                       "/lib/_library/broll/1 Desk work/", "/lib/.trash/", "/elsewhere/", "/lib2/Inbox"]
        #expect(Library.changedProjects(ignored, root: root) == [])
    }

    @Test func postsMatterForTheQueue() {
        let session = Store.dir(root.appending(path: "Inbox/2026-10-03-x"))
        #expect(PostQueue.changedSessions([session.path + "/posts/", session.path], root: root) == [session])
        #expect(PostQueue.changedSessions([session.path + "/edits/", "/lib/_library/comments/suggestions/", "/lib2/X/Y"], root: root) == [])
        #expect(PostQueue.changedSessions([session.path, "/lib/Inbox"], root: root) == nil)
        #expect(PostQueue.changedSessions(["/lib"], root: root) == nil)
    }
}
