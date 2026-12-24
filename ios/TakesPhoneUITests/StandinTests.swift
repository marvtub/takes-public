import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class StandinTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StandinURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        session = nil
        super.tearDown()
    }

    func testOnlySuccessfulResponsesAnswer() {
        XCTAssertTrue(standinAnswers(server: "https://x.test", path: "/ok", session: session))
        XCTAssertFalse(standinAnswers(server: "https://x.test", path: "/error", session: session))
        XCTAssertFalse(standinAnswers(server: "https://x.test", path: "/missing", session: session))
    }

    func testTimedOutRequestIsCancelled() {
        XCTAssertFalse(
            standinAnswers(
                server: "https://x.test",
                path: "/slow",
                session: session,
                timeout: 0.01,
                waitUntilRequestStarts: {
                    XCTAssertEqual(
                        StandinURLProtocol.started.wait(timeout: .now() + 5),
                        .success,
                        "the stalled request did not start"
                    )
                }
            )
        )
        XCTAssertTrue(
            StandinURLProtocol.cancelled.wait(timeout: .now() + 1) == .success,
            "the timed-out request was not cancelled"
        )
    }
}

private final class StandinURLProtocol: URLProtocol {
    static let started = DispatchSemaphore(value: 0)
    static let cancelled = DispatchSemaphore(value: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard request.url?.path != "/slow" else {
            Self.started.signal()
            return
        }
        let status: Int
        switch request.url?.path {
        case "/ok": status = 204
        case "/error": status = 500
        default: status = 404
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url?.path == "/slow" { Self.cancelled.signal() }
    }
}
