import Foundation
import Testing
import os
@testable import Takes

@MainActor struct ScreenRecordingTests {
    @Test func missingStopCompletionReleasesTheStreamAndIgnoresLateCallbacks() async throws {
        let clock = RecorderTestClock()
        let starts = OSAllocatedUnfairLock(uncheckedState: [(Error?) -> Void]())
        let stops = OSAllocatedUnfairLock(uncheckedState: [(Error?) -> Void]())
        let screen = ScreenRecorder(deadline: clock.schedule)
        let native = ScreenRecorder.StreamRecording(
            start: { callback in
                #expect(clock.has(ScreenRecorder.startLimit))
                starts.withLockUnchecked { $0.append(callback) }
            },
            stop: { callback in
                #expect(clock.has(ScreenRecorder.stopLimit))
                stops.withLockUnchecked { $0.append(callback) }
            })

        let firstStart = Task { try await screen.startRecording(native) }
        try await CaptureTestRig.until { starts.withLockUnchecked { $0.count == 1 } }
        starts.withLockUnchecked { $0[0] }(nil)
        try #require(clock.fire(ScreenRecorder.recordingCallbackGrace))
        _ = try await firstStart.value

        let firstStop = Task { await screen.stopRecording() }
        try await CaptureTestRig.until { stops.withLockUnchecked { $0.count == 1 } }
        try #require(clock.fire(ScreenRecorder.stopLimit))
        #expect(await firstStop.value == false)

        let nextStart = Task { try await screen.startRecording(native) }
        try await CaptureTestRig.until { starts.withLockUnchecked { $0.count == 2 } }
        starts.withLockUnchecked { $0[1] }(nil)
        try #require(clock.fire(ScreenRecorder.recordingCallbackGrace))
        _ = try await nextStart.value

        let nextStop = Task { await screen.stopRecording() }
        try await CaptureTestRig.until { stops.withLockUnchecked { $0.count == 2 } }
        stops.withLockUnchecked { $0[0] }(RecorderError("Late stop error"))
        #expect(screen.hasActiveCapture)
        try #require(clock.fire(ScreenRecorder.stopLimit))
        #expect(await nextStop.value == false)
        #expect(!screen.hasActiveCapture)
    }

    @Test func missingStartCompletionAlsoReleasesTheStartingTask() async throws {
        let clock = RecorderTestClock()
        let started = OSAllocatedUnfairLock(initialState: false)
        let screen = ScreenRecorder(deadline: clock.schedule)
        let native = ScreenRecorder.StreamRecording(
            start: { _ in started.withLock { $0 = true } },
            stop: { callback in callback(RecorderError("No stream started")) })
        let start = Task { try await screen.startRecording(native) }
        try await CaptureTestRig.until { started.withLock { $0 } }
        try #require(clock.fire(ScreenRecorder.startLimit))
        await #expect(throws: RecorderError.self) { try await start.value }
        #expect(await screen.stopRecording() == false)
        #expect(!screen.hasActiveCapture)
    }
}
