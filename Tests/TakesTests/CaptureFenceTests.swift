import AppKit
import Testing
@testable import Takes

@MainActor final class CaptureTestRig {
    let root: URL
    let app: AppModel
    private let defaults: UserDefaults
    let devices: Devices

    /// Gates let tests hold native device work until they have checked the app's state.
    final class Devices {
        var warmup: CheckedContinuation<Bool, Never>?
        var start: CheckedContinuation<Date, Error>?
        var stop: CheckedContinuation<Void, Never>?
        var holdWarmup = false
        var holdStart = false
        var holdStop = false
        var starts = 0
        var startURLs: [URL] = []
        var cameraFinished = true
        var screenFinished = true
    }

    init() throws {
        let id = "capture-test-\(UUID())"
        root = FileManager.default.temporaryDirectory.appending(path: id)
        defaults = try #require(UserDefaults(suiteName: id))
        defaults.set(false, forKey: "countdown")
        defaults.set(false, forKey: "autoScroll")
        let devices = Devices()
        self.devices = devices
        let library = Library(root: root)
        app = AppModel(library: library, captureDevices: .init(
            resumeCamera: {
                guard devices.holdWarmup else { return false }
                return await withCheckedContinuation { devices.warmup = $0 }
            }, startCamera: { url in
                devices.starts += 1
                devices.startURLs.append(url)
                try Data("camera \(devices.starts)".utf8).write(to: url)
                guard devices.holdStart else { return Date() }
                return try await withCheckedThrowingContinuation { devices.start = $0 }
            }, startScreen: { url, _ in
                try Data("screen".utf8).write(to: url)
                try Data("cursor".utf8).write(to: CursorLog.file(for: url))
                return Date()
            },
            cancelStart: { devices.start?.resume(throwing: CancellationError()); devices.start = nil },
            stopCamera: {
                if devices.holdStop { await withCheckedContinuation { devices.stop = $0 } }
                return devices.cameraFinished
            }, stopScreen: { devices.screenFinished }), recordingDefaults: defaults)
        app.screen.displays = [.init(id: 1, name: "Studio", key: "test-display")]
        app.screen.prepareSelection()
    }

    func remove() {
        devices.warmup?.resume(returning: false); devices.warmup = nil
        devices.start?.resume(throwing: CancellationError()); devices.start = nil
        devices.stop?.resume(); devices.stop = nil
        defaults.removePersistentDomain(forName: root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }

    static func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }
}

@MainActor struct CaptureFenceTests {
    @Test func recordIntentDismissesProjectTrashAndRejectsItsStaleConfirmation() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        let library = app.library
        let project = Project(url: try #require(library.createProject("Recording")))
        let session = try #require(library.createSession(in: project.url))
        app.askToTrashProject(project)
        let old = try #require(app.projectTrash)
        var moved: [URL] = []
        func move(_ url: URL) { moved.append(url) }

        rig.devices.holdWarmup = true
        app.toggleRecord()
        #expect(app.phase == .idle && app.captureFenced)
        #expect(app.projectTrash == nil)
        app.askToTrashProject(project)
        #expect(app.projectTrash == nil)
        app.confirmProjectTrash(old, move: move)
        library.trashProject(project.url, move: move)
        #expect(moved.isEmpty)
        #expect(library.current === session)

        try await CaptureTestRig.until { rig.devices.warmup != nil }
        app.toggleRecord()
        library.trashProject(project.url, move: move)
        #expect(moved.isEmpty)
        rig.devices.warmup?.resume(returning: false); rig.devices.warmup = nil
        try await CaptureTestRig.until { !app.captureFenced }

        app.askToTrashProject(project)
        let new = try #require(app.projectTrash)
        app.confirmProjectTrash(old, move: move)
        #expect(moved.isEmpty)
        #expect(app.projectTrash?.id == new.id)
        app.confirmProjectTrash(new, move: move)
        #expect(moved == [project.url])
        #expect(app.projectTrash == nil)
    }

    @Test func admissionAndWarmupCleanupOwnTheFence() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        rig.devices.holdWarmup = true
        app.toggleRecord()
        #expect(app.phase == .idle && app.captureFenced && app.captureEpoch == 1)
        app.toggleRecord()
        #expect(!app.admitRecord())
        try await CaptureTestRig.until { rig.devices.warmup != nil }
        #expect(app.phase == .warming)
        app.toggleRecord()
        #expect(app.phase == .idle && app.captureFenced)
        #expect(!app.admitRecord())
        rig.devices.holdWarmup = false
        rig.devices.warmup?.resume(returning: false); rig.devices.warmup = nil
        try await CaptureTestRig.until { !app.captureFenced }
        #expect(app.captureEpoch == 2 && rig.devices.starts == 0)

        app.toggleRecord()
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }
        rig.devices.holdStop = true
        app.restartTake()
        #expect(app.phase == .finishing && app.captureEpoch == 3)
        app.toggleRecord()
        try await CaptureTestRig.until { rig.devices.stop != nil }
        rig.devices.stop?.resume(); rig.devices.stop = nil
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }
        #expect(rig.devices.starts == 2 && app.captureEpoch == 3)

        app.toggleRecord()
        #expect(app.phase == .finishing && app.captureFenced)
        try await CaptureTestRig.until { rig.devices.stop != nil }
        rig.devices.stop?.resume(); rig.devices.stop = nil
        try await CaptureTestRig.until { !app.captureFenced }
        #expect(app.phase == .idle && app.captureEpoch == 4)
        #expect(app.library.current?.meta.takes.count == 1)
    }

    @Test func externalChangesWaitForCaptureCleanupEvenWhenCancelled() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        let doc = try #require(app.library.createSession())
        app.posts.scan(rig.root)
        rig.devices.holdWarmup = true
        app.toggleRecord()
        try await CaptureTestRig.until { rig.devices.warmup != nil }
        app.toggleRecord()
        try FileManager.default.createDirectory(at: rig.root.appending(path: "External"), withIntermediateDirectories: true)
        PostFile.write(.init(text: "Added", media: nil), to: doc.url)
        NotificationCenter.default.post(name: .takesFilesChanged, object: [rig.root.path, doc.url.appending(path: "posts").path])
        #expect(app.library.projects.count == 1 && app.posts.posts.isEmpty)
        rig.devices.warmup?.resume(returning: false); rig.devices.warmup = nil
        try await CaptureTestRig.until { !app.captureFenced && app.posts.posts.count == 1 }
        #expect(app.library.projects.count == 2)
        #expect(app.library.current === doc)
    }

    @Test func countdownStyleIsReadOnceAtAdmission() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        rig.devices.holdWarmup = true
        let original = StageCountdownStyle(look: .pill, accent: .blue, anchor: .bottom)
        var next = original
        var reads = 0
        func style() -> StageCountdownStyle? { reads += 1; return next }
        #expect(rig.app.admitRecord(style: style))
        next = StageCountdownStyle()
        #expect(!rig.app.admitRecord(style: style))
        try await CaptureTestRig.until { rig.devices.warmup != nil }
        #expect(rig.app.stageCountdown == original && reads == 1)
        rig.app.toggleRecord()
        rig.devices.warmup?.resume(returning: false); rig.devices.warmup = nil
        try await CaptureTestRig.until { !rig.app.captureFenced }
        #expect(rig.app.stageCountdown == nil)
    }

    @Test func recordIntentKeepsTheSameSessionThroughRestartAndSave() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app, library = app.library
        let other = try #require(library.createProject("Other"))
        let otherDoc = try #require(library.createSession(in: other))
        let project = try #require(library.createProject("Recording"))
        let doc = try #require(library.createSession(in: project))
        let original = doc.url

        app.toggleRecord()
        #expect(library.createSession() == nil)
        library.select(otherDoc.url)
        library.selectedProject = other
        library.selectedSessions = [otherDoc.url]
        #expect(library.current === doc)
        #expect(library.selectedProject == project)
        #expect(library.selectedSessions == [original])
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }

        let imported = library.numberForImportedTake(in: doc)
        let importedFile = SessionDoc.takeFile(number: imported, slug: "", kind: .camera, ext: "mov")
        try Data("phone".utf8).write(to: original.appending(path: importedFile))
        doc.addTakes([Take(number: imported, kind: .camera, file: importedFile, startedAt: Date())], prepare: false)
        #expect(Store.readMeta(original)?.takes.map(\.number) == [2])

        rig.devices.holdStop = true
        app.restartTake()
        try await CaptureTestRig.until { rig.devices.stop != nil }
        #expect(library.createSession(in: other) == nil)
        library.moveSessions([original], to: other)
        #expect(FileManager.default.fileExists(atPath: original.path))
        rig.devices.stop?.resume(); rig.devices.stop = nil
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }
        let outputPaths = rig.devices.startURLs
        #expect(Set(outputPaths).count == 2)
        #expect(outputPaths.allSatisfy { $0.deletingLastPathComponent().deletingLastPathComponent().path == original.path })

        rig.devices.holdStop = false
        app.toggleRecord()
        try await CaptureTestRig.until { !app.captureFenced }
        let saved = try #require(Store.readMeta(original)?.takes)
        #expect(saved.map(\.number).sorted() == [1, 2])
        let take = try #require(saved.first { $0.number == 1 })
        #expect(take.number == 1 && take.file == "take-01-camera.mov")
        #expect(try String(contentsOf: original.appending(path: take.file), encoding: .utf8) == "camera 2")
        #expect(Store.readMeta(otherDoc.url)?.takes.isEmpty == true)
        #expect(library.createSession(in: other) != nil)
    }

    @Test func phoneAndLibraryCannotMoveRenameOrTrashThePinnedFolderDuringCountdown() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app, library = app.library
        let other = try #require(library.createProject("Other"))
        let project = try #require(library.createProject("Recording"))
        let doc = try #require(library.createSession(in: project))
        let original = doc.url
        let server = PhoneServer(root: library.root, demo: true, app: app)
        let query = ["id": "Recording/\(original.lastPathComponent)"]
        func status(_ path: String, _ body: [String: String]) async throws -> Int? {
            var request = PhoneRequest(method: "POST", path: path, query: query)
            request.body = try JSONEncoder().encode(body)
            switch await server.respond(request) {
            case .json(_, let status), .status(let status, _): return status
            default: return nil
            }
        }

        app.countdownOn = true
        rig.devices.holdWarmup = true
        app.toggleRecord()
        library.moveSessions([original], to: other)
        library.trashSessions([original])
        app.rename(doc, to: "Too early")
        #expect(FileManager.default.fileExists(atPath: original.path))
        try await CaptureTestRig.until { rig.devices.warmup != nil }
        rig.devices.warmup?.resume(returning: false); rig.devices.warmup = nil
        try await CaptureTestRig.until { if case .countdown = app.phase { true } else { false } }
        #expect(try await status("/api/move", ["project": "Other"]) == 409)
        #expect(try await status("/api/rename", ["what": "session", "name": "Renamed"]) == 409)
        #expect(try await status("/api/trash", ["what": "session"]) == 409)
        #expect(try await status("/api/rename", ["what": "project", "project": "Recording", "name": "Renamed"]) == 409)
        #expect(try await status("/api/trash", ["what": "project", "project": "Recording"]) == 409)
        #expect(library.renameProject(project, to: "Renamed") == nil)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(library.current === doc)

        app.toggleRecord()
        try await CaptureTestRig.until { !app.captureFenced }
        #expect(try await status("/api/move", ["project": "Other"]) == 200)
    }

    @Test func unfinishedOutputIsDiscardedAndTheNextTakeCanRecord() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        rig.devices.cameraFinished = false
        app.toggleRecord()
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }
        let doc = try #require(app.library.current)
        let output = try #require(rig.devices.startURLs.first)
        app.toggleRecord()
        try await CaptureTestRig.until { !app.captureFenced }
        #expect(app.error != nil)
        #expect(doc.meta.takes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: doc.url.appending(path: output.lastPathComponent).path))

        rig.devices.cameraFinished = true
        app.toggleRecord()
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }
        #expect(rig.devices.startURLs.last != output)
        app.toggleRecord()
        try await CaptureTestRig.until { !app.captureFenced }
        #expect(doc.meta.takes.map(\.number) == [1])
    }

    @Test func aCameraTimeoutStillSavesTheFinishedScreenAndCursorLog() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        let app = rig.app
        app.mode = .cameraScreen
        rig.devices.cameraFinished = false
        app.toggleRecord()
        try await CaptureTestRig.until { if case .recording = app.phase { true } else { false } }
        let doc = try #require(app.library.current)
        app.toggleRecord()
        try await CaptureTestRig.until { !app.captureFenced }

        #expect(app.error?.contains("camera") == true)
        let take = try #require(doc.meta.takes.first)
        #expect(doc.meta.takes.map(\.kind) == [.screen])
        let file = doc.fileURL(take)
        #expect(try String(contentsOf: file, encoding: .utf8) == "screen")
        #expect(try String(contentsOf: CursorLog.file(for: file), encoding: .utf8) == "cursor")
    }

    @Test func cancelWhileStartingKeepsTheFenceUntilDeviceCleanup() async throws {
        let rig = try CaptureTestRig()
        defer { rig.remove() }
        rig.devices.holdStart = true
        rig.devices.holdStop = true
        rig.app.toggleRecord()
        try await CaptureTestRig.until { rig.devices.start != nil }
        #expect(rig.app.phase == .starting)
        rig.app.toggleRecord()
        try await CaptureTestRig.until { rig.devices.stop != nil }
        #expect(!rig.app.admitRecord())
        rig.devices.stop?.resume(); rig.devices.stop = nil
        try await CaptureTestRig.until { !rig.app.captureFenced }
        #expect(rig.app.phase == .idle && rig.app.error == nil && rig.app.captureEpoch == 2)
        #expect(rig.app.library.current?.meta.takes.isEmpty == true)
    }
}
