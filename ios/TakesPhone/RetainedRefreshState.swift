/// Keeps the last successful value while a screen refreshes.
struct RetainedRefreshState<Value> {
    private(set) var value: Value?
    private(set) var failure: String?
    private var latest = LatestRefresh()

    var showsRefreshWarning: Bool { value != nil && failure != nil }

    mutating func begin() -> UInt { latest.begin() }

    mutating func succeed(_ value: Value, for request: UInt) {
        guard latest.accepts(request) else { return }
        self.value = value
        failure = nil
    }

    mutating func fail(_ message: String, for request: UInt) {
        guard latest.accepts(request) else { return }
        failure = message
    }
}
