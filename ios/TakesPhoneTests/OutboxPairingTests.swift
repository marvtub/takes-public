import Network
import XCTest
@testable import Takes

final class OutboxPairingTests: XCTestCase {
    @MainActor
    func testOwnerlessQueueIsQuarantinedEvenWithAnExistingPairing() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = Outbox.Op(.say, session: "A/video", path: "/api/chat", json: ["text": "Private to A"])
        let bytes = try JSONEncoder().encode([legacy])
        let file = root.appending(path: "ops.json")
        try bytes.write(to: file)
        // The old app paired B after forgetting A, then upgraded before flushing A's queue.
        for _ in 0..<2 {
            let model = Model(outboxDirectory: root)
            model.outbox.rawForTesting = { _ in XCTFail("A's legacy content reached B"); return Data() }
            model.prepareOutboxTest(owner: "existing-pair-b")
            await model.outbox.flush()
            XCTAssertTrue(model.outbox.ops.isEmpty)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    @MainActor
    func testNewPairingNeverSendsPreviousPairingsQueue() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Model(outboxDirectory: root)
        model.prepareOutboxTest(owner: "pair-a")
        model.connected = false

        let old = Outbox.Op(.say, session: "A/video", path: "/api/chat", json: ["text": "Private draft"])
        _ = try await model.outbox.send(old)
        XCTAssertEqual(model.outbox.ops.map(\.id), [old.id])

        model.unpair()
        XCTAssertTrue(model.outbox.ops.isEmpty)

        var received: [UUID] = []
        model.outbox.rawForTesting = { request in
            if let value = request.value(forHTTPHeaderField: "X-Takes-Op"), let id = UUID(uuidString: value) {
                received.append(id)
            }
            return Data("{}".utf8)
        }
        model.prepareOutboxTest(owner: "pair-b")
        await model.outbox.flush()

        XCTAssertTrue(received.isEmpty, "The next Mac must not receive the previous Mac's queued change")
        XCTAssertEqual(try storedOperations(in: root).map(\.id), [old.id],
                       "Forgetting a Mac must preserve its quarantined changes")
        let current = Outbox.Op(.say, session: "B/video", path: "/api/chat", json: ["text": "For B"])
        _ = try await model.outbox.send(current)
        XCTAssertEqual(received, [current.id], "Only the current pairing's message is delivered")
    }

    @MainActor
    func testUnpairCancelsQueuedMediaAndIgnoresItsLateSuccess() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outbox = root.appending(path: "outbox")
        let files = outbox.appending(path: "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        var quarantined = Outbox.Op(.take, session: "old/video", path: "/api/upload", method: "PUT")
        quarantined.owner = "forgotten-pair|https://old-mac.x.test"
        quarantined.file = "forgotten.mov"
        try Data("old recording".utf8).write(to: files.appending(path: "forgotten.mov"))
        try JSONEncoder().encode([quarantined]).write(to: outbox.appending(path: "ops.json"), options: .atomic)
        let model = Model(outboxDirectory: outbox)
        model.prepareOutboxTest(owner: "pair-a")
        model.connected = false
        let source = root.appending(path: "private.mov")
        try Data("private recording".utf8).write(to: source)
        XCTAssertTrue(model.outbox.take(source, name: "private.mov", session: "A/video", asTake: true, shot: nil))
        let old = try XCTUnwrap(model.outbox.ops.first)
        let kept = try XCTUnwrap(old.file)
        var cancelled: Set<UUID> = []
        model.uploads.cancelOutboxForTesting = { cancelled.formUnion($0) }

        model.unpair()
        XCTAssertTrue(cancelled.contains(old.id))
        XCTAssertFalse(model.outbox.ownsUpload(old.id))

        model.prepareOutboxTest(owner: "pair-b")
        model.outbox.uploaded(old.id, status: 200, error: nil)
        XCTAssertTrue(model.outbox.ops.isEmpty)
        XCTAssertEqual(try Data(contentsOf: files.appending(path: kept)), Data("private recording".utf8))
        XCTAssertEqual(try Data(contentsOf: files.appending(path: "forgotten.mov")), Data("old recording".utf8))
        let restarted = Model(outboxDirectory: outbox)
        restarted.prepareOutboxTest(owner: "pair-b")
        XCTAssertTrue(restarted.outbox.ops.isEmpty)
        XCTAssertEqual(Set(try storedOperations(in: outbox).map(\.id)), [quarantined.id, old.id])
    }

    @MainActor
    func testLateChatSendCannotEnterTheNextPairingsQueue() async throws {
        try await checkLateChatSend(cancelled: false)
        try await checkLateChatSend(cancelled: true)
    }

    @MainActor
    private func checkLateChatSend(cancelled: Bool) async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Model(outboxDirectory: root)
        model.prepareOutboxTest(owner: "pair-a")
        let started = expectation(description: "old pairing started its send")
        var response: CheckedContinuation<Data, Error>?
        model.outbox.rawForTesting = { _ in
            try await withCheckedThrowingContinuation {
                response = $0
                started.fulfill()
            }
        }

        let send = Task { await model.say("Private to A", in: "A/video") }
        await fulfillment(of: [started], timeout: 10)
        model.unpair()
        model.prepareOutboxTest(owner: "pair-b")
        model.connected = false
        if cancelled { response?.resume(throwing: CancellationError()) }
        else { response?.resume(returning: Data("{}".utf8)) }

        let accepted = await send.value
        XCTAssertFalse(accepted, "A canceled send cannot be accepted by another pairing")
        XCTAssertTrue(model.outbox.ops.isEmpty, "A's message must not be queued for B")
    }

    @MainActor
    func testUnknownLegacyQueueIsNotAdoptedByANewPairing() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = Outbox.Op(.say, session: "A/video", path: "/api/chat", json: ["text": "Private to A"])
        let bytes = try JSONEncoder().encode([legacy])
        let file = root.appending(path: "ops.json")
        try bytes.write(to: file)
        // An old build already forgot A: no credential can prove who owns this queue.
        let model = Model(outboxDirectory: root)
        model.outbox.rawForTesting = { _ in XCTFail("Unknown legacy content was sent"); return Data() }
        model.prepareOutboxTest(owner: "pair-b")
        await model.outbox.flush()
        XCTAssertTrue(model.outbox.ops.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    @MainActor
    func testFailedWritePreservesQuarantinedLegacyBytes() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = Outbox.Op(.say, session: "A/video", path: "/api/chat")
        let file = root.appending(path: "ops.json")
        let bytes = try JSONEncoder().encode([legacy])
        try bytes.write(to: file)
        let outbox = Outbox(directory: root) { _, _ in throw Outbox.StorageError.cannotSave }
        let model = Model(outbox: outbox)
        model.prepareOutboxTest(owner: "pair-b")
        model.connected = false
        do {
            _ = try await outbox.send(Outbox.Op(.say, session: "B/video", path: "/api/chat"))
            XCTFail("A failed durable write must not be accepted")
        } catch is Outbox.StorageError {}
        XCTAssertTrue(outbox.ops.isEmpty, "A failed write must not expose queued content")
        XCTAssertNotNil(model.error)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    @MainActor
    func testUnauthorizedRefreshQuarantinesWithoutDeleting() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "loopback 401 server is ready")
        var connections: [NWConnection] = []
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
            if case .failed(let error) = state { XCTFail("Loopback listener failed: \(error)"); ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated { connections.append(connection) }
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let reply = "HTTP/1.1 401 Unauthorized\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        defer { listener.cancel(); connections.forEach { $0.cancel() } }
        listener.start(queue: .main)
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Model(outboxDirectory: root)
        model.prepareOutboxTest(owner: "pair-a")
        model.connected = false
        let previousServer = model.server
        defer { model.server = previousServer }
        model.server = "http://127.0.0.1:\(port.rawValue)"
        let op = Outbox.Op(.say, session: "A/video", path: "/api/chat")
        _ = try await model.outbox.send(op)
        let bytes = try Data(contentsOf: root.appending(path: "ops.json"))

        await model.refresh()

        XCTAssertEqual(model.phase, .pairing)
        XCTAssertNil(model.outboxOwner)
        XCTAssertTrue(model.outbox.ops.isEmpty)
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "ops.json")), bytes)
    }

    private func storedOperations(in directory: URL) throws -> [Outbox.Op] {
        try JSONDecoder().decode([Outbox.Op].self, from: Data(contentsOf: directory.appending(path: "ops.json")))
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "outbox-pairing-tests-\(UUID())")
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
