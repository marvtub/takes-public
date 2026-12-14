import AVFoundation
import Testing
import os
@testable import Takes

// The camera writes HEVC at a set bitrate (CameraRecorder.swift).
struct CameraBitrateTests {
    @Test func bitrateScalesWithPixels() {
        #expect(CameraRecorder.bitrate(CMVideoDimensions(width: 1080, height: 1920)) == 20_000_000)
        #expect(CameraRecorder.bitrate(CMVideoDimensions(width: 1920, height: 1080)) == 20_000_000)
        #expect(CameraRecorder.bitrate(CMVideoDimensions(width: 3840, height: 2160)) == 80_000_000)
    }
}

@MainActor struct CameraRecordingTests {
    @Test func stopWaitsForTheMatchingFinishCallback() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "camera-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "take.mov")
        let submitted = OSAllocatedUnfairLock(uncheckedState: [AVCaptureFileOutputRecordingDelegate]())
        let stops = OSAllocatedUnfairLock(initialState: 0)
        let finished = OSAllocatedUnfairLock(initialState: 0)
        let camera = CameraRecorder(fileRecording: .init(
            start: { _, delegate in submitted.withLockUnchecked { $0.append(delegate) } },
            stop: { stops.withLock { $0 += 1 } }),
            deadline: { _, _, _ in })  // This test checks callback matching; a busy Mac must not hit the start limit.
        let output = AVCaptureMovieFileOutput()
        func drainCameraQueue() async {
            await withCheckedContinuation { continuation in CameraRecorder.queue.async { continuation.resume() } }
        }

        let first = Task { try await camera.startRecording(to: file) }
        try await CaptureTestRig.until { submitted.withLockUnchecked { $0.count == 1 } }
        let old = submitted.withLockUnchecked { $0[0] }
        old.fileOutput?(output, didStartRecordingTo: file, from: [])
        _ = try await first.value
        camera.stopRecording { _ in finished.withLock { $0 += 1 } }
        await drainCameraQueue()
        #expect(finished.withLock { $0 } == 0)
        old.fileOutput(output, didFinishRecordingTo: file, from: [], error: nil)
        await drainCameraQueue()
        #expect(finished.withLock { $0 } == 1)

        let second = Task { try await camera.startRecording(to: file) }
        try await CaptureTestRig.until { submitted.withLockUnchecked { $0.count == 2 } }
        let current = submitted.withLockUnchecked { $0[1] }
        camera.cancelStart()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(!output.isRecording)
        camera.stopRecording { _ in finished.withLock { $0 += 1 } }
        camera.stopRecording { _ in finished.withLock { $0 += 1 } }
        old.fileOutput(output, didFinishRecordingTo: file, from: [], error: nil)
        await drainCameraQueue()
        #expect(stops.withLock { $0 } == 2)
        #expect(finished.withLock { $0 } == 1)

        current.fileOutput(output, didFinishRecordingTo: file, from: [], error: nil)
        await drainCameraQueue()
        #expect(finished.withLock { $0 } == 3)
    }

    @Test func missingFinishResetsTheCameraAndIgnoresTheOldDelegate() async throws {
        let clock = RecorderTestClock()
        let delegates = OSAllocatedUnfairLock(uncheckedState: [AVCaptureFileOutputRecordingDelegate]())
        let stopped = OSAllocatedUnfairLock(initialState: [Bool]())
        let armed = OSAllocatedUnfairLock(initialState: [Bool]())
        let camera = CameraRecorder(fileRecording: .init(
            start: { _, delegate in
                armed.withLock { $0.append(clock.has(CameraRecorder.startLimit)) }
                delegates.withLockUnchecked { $0.append(delegate) }
            },
            stop: { armed.withLock { $0.append(clock.has(CameraRecorder.stopLimit)) } }), deadline: clock.schedule)
        let output = AVCaptureMovieFileOutput()
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mov")

        let first = Task { try await camera.startRecording(to: url) }
        try await CaptureTestRig.until { delegates.withLockUnchecked { $0.count == 1 } }
        let old = delegates.withLockUnchecked { $0[0] }
        old.fileOutput?(output, didStartRecordingTo: url, from: [])
        _ = try await first.value
        camera.stopRecording { result in stopped.withLock { $0.append(result) } }
        camera.stopRecording { result in stopped.withLock { $0.append(result) } }
        try await CaptureTestRig.until { armed.withLock { $0.count == 2 } }
        try #require(clock.fire(CameraRecorder.stopLimit))
        try await CaptureTestRig.until { stopped.withLock { $0.count == 2 } }
        #expect(stopped.withLock { $0 } == [false, false])

        let next = Task { try await camera.startRecording(to: url) }
        try await CaptureTestRig.until { delegates.withLockUnchecked { $0.count == 2 } }
        let current = delegates.withLockUnchecked { $0[1] }
        current.fileOutput?(output, didStartRecordingTo: url, from: [])
        _ = try await next.value
        camera.stopRecording { result in stopped.withLock { $0.append(result) } }
        old.fileOutput(output, didFinishRecordingTo: url, from: [], error: nil)
        await withCheckedContinuation { continuation in CameraRecorder.queue.async { continuation.resume() } }
        #expect(stopped.withLock { $0 } == [false, false])
        current.fileOutput(output, didFinishRecordingTo: url, from: [], error: nil)
        try await CaptureTestRig.until { stopped.withLock { $0.count == 3 } }
        #expect(stopped.withLock { $0 } == [false, false, true])
        #expect(armed.withLock { $0 }.allSatisfy { $0 })
    }

    @Test func missingStartAndFinishCallbacksReleaseCameraCleanup() async throws {
        let clock = RecorderTestClock()
        let started = OSAllocatedUnfairLock(initialState: false)
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let camera = CameraRecorder(fileRecording: .init(
            start: { _, _ in started.withLock { $0 = true } },
            stop: { stopped.withLock { $0 = true } }), deadline: clock.schedule)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mov")
        let first = Task { try await camera.startRecording(to: url) }
        try await CaptureTestRig.until { started.withLock { $0 } }
        try #require(clock.fire(CameraRecorder.startLimit))
        await #expect(throws: RecorderError.self) { try await first.value }
        #expect(stopped.withLock { $0 })

        let cleanup = Task { await camera.stopRecording() }
        try #require(clock.fire(CameraRecorder.stopLimit))
        #expect(await cleanup.value == false)
    }
}

final class RecorderTestClock: @unchecked Sendable {
    private struct Deadline {
        let interval: TimeInterval
        let queue: DispatchQueue
        let work: @Sendable () -> Void
    }
    private let jobs = OSAllocatedUnfairLock(uncheckedState: [Deadline]())

    func schedule(_ interval: TimeInterval, _ queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
        jobs.withLockUnchecked { $0.append(Deadline(interval: interval, queue: queue, work: work)) }
    }

    func has(_ interval: TimeInterval) -> Bool {
        jobs.withLockUnchecked { $0.contains { $0.interval == interval } }
    }

    func fire(_ interval: TimeInterval) -> Bool {
        let job = jobs.withLockUnchecked { due -> Deadline? in
            guard let index = due.firstIndex(where: { $0.interval == interval }) else { return nil }
            return due.remove(at: index)
        }
        guard let job else { return false }
        job.queue.async(execute: job.work)
        return true
    }
}

// Looking for cameras loads AVFoundation's device plugins: 120–230 ms on the main thread, the
// second freeze after each launch (2026-11-06). The look runs on its own queue now.
@MainActor
struct CameraDiscoveryTests {
    @Test func devicesAreFoundOffTheMainThread() async throws {
        let lock = NSLock()
        nonisolated(unsafe) var onMain: [Bool] = []
        let old = CameraRecorder.look
        defer { CameraRecorder.look = old }
        CameraRecorder.look = {
            lock.withLock { onMain.append(Thread.isMainThread) }
            return CameraRecorder.Devices(defaultVideo: "fake-camera", defaultAudio: "fake-mic")
        }
        let camera = CameraRecorder()
        camera.refreshDevices()
        // Wait for the state, not for a time.
        for _ in 0..<500 where camera.videoID == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(camera.videoID == "fake-camera")
        #expect(!lock.withLock { onMain }.isEmpty)
        #expect(lock.withLock { onMain }.allSatisfy { !$0 })
    }
}
