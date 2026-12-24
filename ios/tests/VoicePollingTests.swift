import Foundation

// Runs without UIKit: swiftc TakesPhone/VoicePolling.swift tests/VoicePollingTests.swift.
@main
@MainActor
struct VoicePollingTests {
    private static func waitUntil(seconds: Double = 60, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    final class Probe {
        var checks = 0
        var loads = 0

        func isRunning() -> Bool {
            checks += 1
            return checks <= 3
        }
    }

    final class RunningProbe {
        var running = true
        var loads = 0
        var resumeDelay: (() -> Void)?
    }

    static func main() async {
        let probe = Probe()
        let polling = Task {
            try? await VoicePolling.run(
                while: probe.isRunning,
                delay: { try await Task.sleep(for: .seconds(60)) },
                load: { probe.loads += 1 }
            )
        }

        guard await waitUntil({ probe.checks > 0 }) else {
            polling.cancel()
            preconditionFailure("Timed out waiting for voice polling to check its running state")
        }
        polling.cancel()
        await polling.value

        precondition(probe.loads == 0, "Cancelling polling must not load again")

        let runningProbe = RunningProbe()
        let statePolling = Task {
            await VoicePolling.run(
                while: { runningProbe.running },
                delay: {
                    await withCheckedContinuation { continuation in
                        runningProbe.resumeDelay = continuation.resume
                    }
                },
                load: { runningProbe.loads += 1 }
            )
        }

        guard await waitUntil({ runningProbe.resumeDelay != nil }) else {
            statePolling.cancel()
            preconditionFailure("Timed out waiting for voice polling to begin its delay")
        }
        runningProbe.running = false
        runningProbe.resumeDelay?()
        await statePolling.value

        precondition(runningProbe.loads == 0, "Stopping polling during its delay must not load again")
        print("Voice polling: cancellation and stopped state prevented further loads")
    }
}
