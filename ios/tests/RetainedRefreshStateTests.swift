import Foundation

// Runs without UIKit:
// swiftc TakesPhone/LatestRefresh.swift TakesPhone/RetainedRefreshState.swift tests/RetainedRefreshStateTests.swift -o /tmp/retained-refresh-tests

enum Cache {
    static func save<T: Encodable>(_ value: T, _ key: String) {}
    static func saveData(_ data: Data, _ key: String) {}
}

@main
struct RetainedRefreshStateTests {
    static func main() {
        sequentialRefreshesRetainDataAndShowTheWarning()
        olderSuccessCannotHideNewerFailure()
        olderFailureCannotAddWarningAfterNewerSuccess()
        initialFailureRejectsAnOlderSuccess()
        sameValueSuccessRejectsAnOlderFailure()
        print("Retained refresh state: all checks passed")
    }

    private static func sequentialRefreshesRetainDataAndShowTheWarning() {
        var state = RetainedRefreshState<String>()

        let first = state.begin()
        state.succeed("current work", for: first)
        let failed = state.begin()
        state.fail("The Mac did not answer.", for: failed)
        precondition(state.value == "current work", "A refresh failure must retain the last successful value")
        precondition(state.failure == "The Mac did not answer.", "A refresh failure must be visible beside retained data")
        precondition(state.showsRefreshWarning, "Work must show the refresh warning beside retained data")

        let next = state.begin()
        state.succeed("new work", for: next)
        precondition(state.value == "new work")
        precondition(state.failure == nil, "A successful refresh must clear the earlier failure")
        precondition(!state.showsRefreshWarning, "Work must hide the warning after a successful refresh")
    }

    private static func olderSuccessCannotHideNewerFailure() {
        var state = RetainedRefreshState<String>()
        let first = state.begin()
        state.succeed("current work", for: first)
        let older = state.begin()
        let newer = state.begin()

        state.fail("The new refresh failed.", for: newer)
        state.succeed("stale work", for: older)

        precondition(state.value == "current work", "An older success replaced the retained Work data")
        precondition(state.failure == "The new refresh failed.", "An older success hid the newer failure")
        precondition(state.showsRefreshWarning, "Work must keep showing the newer refresh failure")
    }

    private static func olderFailureCannotAddWarningAfterNewerSuccess() {
        var state = RetainedRefreshState<String>()
        let older = state.begin()
        let newer = state.begin()

        state.succeed("new work", for: newer)
        state.fail("The old refresh failed.", for: older)

        precondition(state.value == "new work", "The newer success was not retained")
        precondition(state.failure == nil, "An older failure added a stale warning")
        precondition(!state.showsRefreshWarning, "Work showed a warning from an older refresh")
    }

    private static func initialFailureRejectsAnOlderSuccess() {
        var state = RetainedRefreshState<Int>()
        let older = state.begin()
        let newer = state.begin()
        state.fail("Latest load failed", for: newer)
        state.succeed(1, for: older)
        precondition(state.value == nil, "An older Work success replaced the latest initial failure")
        precondition(state.failure == "Latest load failed", "An older Work success cleared the latest failure")
        precondition(!state.showsRefreshWarning, "Without a prior snapshot, Work must show the initial failure")
    }

    private static func sameValueSuccessRejectsAnOlderFailure() {
        var state = RetainedRefreshState<Int>()
        let initial = state.begin()
        state.succeed(2, for: initial)
        let older = state.begin()
        let newer = state.begin()
        state.succeed(2, for: newer)
        state.fail("Old load failed", for: older)
        precondition(state.value == 2, "The latest equal-valued Work snapshot must remain")
        precondition(state.failure == nil, "An older failure added a warning after a successful same-value refresh")
        precondition(!state.showsRefreshWarning, "A successful same-value refresh must retain fresh status")
    }
}
