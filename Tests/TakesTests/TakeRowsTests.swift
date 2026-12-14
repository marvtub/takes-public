import Foundation
import Testing
@testable import Takes

@MainActor struct TakeRowsTests {
    private func seed(_ rig: CaptureTestRig, count: Int = 2) throws -> SessionDoc {
        let folder = rig.root.appending(path: "Project/2026-11-22-test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = Date(timeIntervalSince1970: 1_793_000_000)
        var meta = SessionMeta(title: "Test", createdAt: day)
        meta.takes = (1...count).map {
            Take(number: $0, kind: .camera, file: "take-\($0)-camera.mov", startedAt: day, duration: 1)
        }
        for take in meta.takes { try Data("temp take".utf8).write(to: folder.appending(path: take.file)) }
        try Store.encoder.encode(meta).write(to: folder.appending(path: "session.json"))
        // Register the fixture's project before opening its session, just like the sidebar.
        rig.app.library.reload()
        rig.app.library.select(folder)
        return try #require(rig.app.library.current)
    }

    @Test func nativeActionsUseTheDisplayedGroupAndClearItsPreview() throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let doc = try seed(rig)
        let take = doc.meta.takes[0]
        func controls() -> TakeRowControls {
            TakeRowControls(app: rig.app, doc: doc, number: take.number, takes: [take], compact: true)
        }
        controls().select(take)
        #expect(rig.app.preview == doc.fileURL(take))
        controls().toggleStar()
        #expect(doc.meta.takes.first?.keeper == true)
        var moved: [URL] = []
        let current = TakeRowControls(app: rig.app, doc: doc, number: take.number, takes: [doc.meta.takes[0]], compact: false)
        current.trash { url in
            try FileManager.default.removeItem(at: url)
            moved.append(url)
        }
        #expect(moved == [doc.fileURL(take)])
        #expect(rig.app.preview == nil)
        #expect(doc.meta.takes.map(\.number) == [2])
    }

    @Test func staleDeleteCannotTrashAReusedFileName() throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let doc = try seed(rig)
        let original = doc.meta.takes[0]
        let controls = TakeRowControls(app: rig.app, doc: doc, number: original.number, takes: [original], compact: true)
        var replacement = doc.meta
        replacement.takes[0].startedAt += 30
        try Store.encoder.encode(replacement).write(to: doc.url.appending(path: "session.json"), options: .atomic)
        controls.trash { _ in Issue.record("Stale Trash reached the mutation.") }
        controls.select(original)
        #expect(rig.app.preview == nil)
        #expect(doc.meta.takes.first?.startedAt == replacement.takes.first?.startedAt)
        #expect(FileManager.default.fileExists(atPath: doc.fileURL(original).path))
        #expect(TakeRowIdentity(number: original.number, takes: [original, original]) == nil)
    }

    @Test func captureRejectsPlayAndTrashBeforeWarmingAndAfterCancel() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let doc = try seed(rig)
        let take = doc.meta.takes[0]
        let displayed = TakeRowControls(app: rig.app, doc: doc, number: take.number, takes: [take], compact: false)
        rig.devices.holdWarmup = true
        rig.app.toggleRecord()
        #expect(rig.app.captureFenced && rig.app.phase == .idle)
        displayed.select(take)
        displayed.trash { _ in Issue.record("Trash reached the mutation during capture.") }
        #expect(rig.app.preview == nil)
        try await CaptureTestRig.until { rig.devices.warmup != nil }
        // A pending library refresh runs when capture ends. The fresh controls must still work.
        NotificationCenter.default.post(name: .takesFilesChanged, object: [rig.root.path])
        rig.app.toggleRecord()
        rig.devices.warmup?.resume(returning: false)
        rig.devices.warmup = nil
        try await CaptureTestRig.until { !rig.app.captureFenced }
        #expect(rig.app.library.current === doc)
        displayed.select(take)
        displayed.trash { _ in Issue.record("Stale Trash crossed the capture fence.") }
        #expect(rig.app.preview == nil)
        TakeRowControls(app: rig.app, doc: doc, number: take.number, takes: [take], compact: true).select(take)
        #expect(rig.app.preview == doc.fileURL(take))
    }

    @Test func snapshotIsBoundedAndWrapperLanesApplyIndependentlyOfIt() throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let doc = try seed(rig, count: 57)
        let selected = doc.fileURL(doc.meta.takes[56])
        let sample = try #require(TakesList.snapshot("record.takes", doc: doc, preview: selected, recording: true))
        let rows = try #require(sample["rows"] as? [[String: Any]])
        #expect(rows.count == 50 && sample["count"] as? Int == 57 && sample["recording"] as? Bool == true)
        #expect((rows.first?["files"] as? [[String: Any]])?.first?["selected"] as? Bool == true)
        #expect(rows.last?["number"] as? Int == 8)
        let layout = try #require(TakeRowLayout(overrides: ["media": [.play, .star], "trailing": []]))
        #expect(layout.leading.isEmpty && layout.media == [.play, .star] && layout.trailing.isEmpty)
        #expect(TakeRowLayout(overrides: ["leading": [.star], "media": [.star]]) == nil)
        #expect(TakeRowLayout(overrides: ["center": [.play]]) == nil)
    }
}
