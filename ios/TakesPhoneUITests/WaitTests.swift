import XCTest

final class WaitTests: XCTestCase {
    func testMissingElementTimeoutNeverTaps() {
        var waitedForHittable = false
        var tapped = false

        let result = readyTap(
            timeout: 0.1,
            waitForExistence: { timeout in
                XCTAssertEqual(timeout, 0.1)
                return false
            },
            waitForHittable: { _ in
                waitedForHittable = true
                return true
            },
            tap: { tapped = true }
        )

        XCTAssertEqual(result, .missing)
        XCTAssertFalse(waitedForHittable)
        XCTAssertFalse(tapped)
    }

    func testNonHittableElementTimeoutNeverTaps() {
        var tapped = false

        let result = readyTap(
            timeout: 0.1,
            waitForExistence: { _ in true },
            waitForHittable: { timeout in
                XCTAssertEqual(timeout, 0.1)
                return false
            },
            tap: { tapped = true }
        )

        XCTAssertEqual(result, .notHittable)
        XCTAssertFalse(tapped)
    }
}
