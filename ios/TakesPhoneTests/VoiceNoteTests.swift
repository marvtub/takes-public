import XCTest
@testable import Takes

final class VoiceNoteTests: XCTestCase {
    @MainActor
    func testASecondStartCannotEnterWhilePermissionIsPending() async {
        let firstStarted = expectation(description: "The first permission check started")
        let permission = PermissionProbe { firstStarted.fulfill() }
        let note = VoiceNote(allowed: permission.ask)

        let first = Task { await note.start() }
        await fulfillment(of: [firstStarted], timeout: 5)

        let second = Task { await note.start() }
        await second.value

        XCTAssertEqual(permission.calls, 1)
        permission.resolveFirst(false)
        await first.value

        await note.start()
        XCTAssertEqual(permission.calls, 2, "A denied permission must release the start reservation")
    }

    @MainActor
    func testCancelBeforePermissionIsGrantedDoesNotStartRecording() async {
        await assertPendingStartIsCancelled(allowed: true)
    }

    @MainActor
    func testCancelBeforePermissionIsDeniedDoesNotShowAnError() async {
        await assertPendingStartIsCancelled(allowed: false)
    }

    @MainActor
    func testTaskCancellationBeforePermissionReturnsDoesNotStartRecording() async {
        await assertPendingStartIsCancelled(allowed: true, cancelTask: true)
    }

    @MainActor
    private func assertPendingStartIsCancelled(allowed: Bool, cancelTask: Bool = false) async {
        let permissionStarted = expectation(description: "Permission is pending")
        let permission = PermissionProbe { permissionStarted.fulfill() }
        let note = VoiceNote(allowed: permission.ask)
        let start = Task { await note.start() }
        await fulfillment(of: [permissionStarted], timeout: 5)

        if cancelTask { start.cancel() } else { note.cancel() }
        permission.resolveFirst(allowed)
        await start.value

        XCTAssertFalse(note.recording, "A cancelled start must not enable the microphone")
        XCTAssertNil(note.started)
        XCTAssertNil(note.error, "A cancelled permission request must not surface an error")

        await note.start()
        XCTAssertEqual(permission.calls, 2, "Cancelling must release the start reservation")
        XCTAssertNotNil(note.error, "A new denied request must still report its error")
    }
}

@MainActor
private final class PermissionProbe {
    private(set) var calls = 0
    private var first: CheckedContinuation<Bool, Never>?
    private let firstStarted: () -> Void

    init(firstStarted: @escaping () -> Void) { self.firstStarted = firstStarted }

    func ask() async -> Bool {
        calls += 1
        guard calls == 1 else { return false }
        return await withCheckedContinuation {
            first = $0
            firstStarted()
        }
    }

    func resolveFirst(_ allowed: Bool) {
        first?.resume(returning: allowed)
        first = nil
    }
}
