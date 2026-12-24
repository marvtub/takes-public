import Foundation

/// Waits for a state, not for a time (2026-12-23). In a full run about 250 tests share the main actor,
/// so a step of a moment can take over 10 s there. Tests with a limit of 1 to 10 s stopped two full runs
/// in a row. Only a failing test waits the whole time, and the sleep lets the other tests run.
/// Each wait has its own limit: with one for two waits, the first can use it up.
func waitFor(isolation: isolated (any Actor)? = #isolation, seconds: Double = 60,
             each: () -> Void = {}, _ ready: () -> Bool) async {
    let end = ContinuousClock.now + .seconds(seconds)
    while !ready() && ContinuousClock.now < end {
        each()
        try? await Task.sleep(for: .milliseconds(20))
    }
}
