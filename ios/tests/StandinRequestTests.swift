import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct StandinRequestTests {
    static func main() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StandinRequestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let ok = try standinData(server: "https://x.test", path: "/ok", session: session)
        precondition(String(decoding: ok, as: UTF8.self) == "ready")

        do {
            _ = try standinData(server: "https://x.test", path: "/error", session: session)
            preconditionFailure("A rejected fixture must throw")
        } catch {
            let diagnostic = error.localizedDescription
            precondition(diagnostic.contains("/error"), "The diagnostic needs the endpoint: \(diagnostic)")
            precondition(diagnostic.contains("500"), "The diagnostic needs the status: \(diagnostic)")
            precondition(diagnostic.contains("fixture rejected"), "The diagnostic needs the response body: \(diagnostic)")
        }

        do {
            _ = try standinData(server: "https://x.test", path: "/transport", session: session)
            preconditionFailure("A transport failure must throw")
        } catch let error as URLError {
            precondition(error.code == .networkConnectionLost, "The underlying transport error must survive")
        }

        do {
            _ = try standinData(
                server: "https://x.test",
                path: "/slow",
                session: session,
                timeout: 0.01,
                waitUntilRequestStarts: {
                    precondition(
                        StandinRequestURLProtocol.started.wait(timeout: .now() + 5) == .success,
                        "The stalled request did not start"
                    )
                }
            )
            preconditionFailure("A stalled request must time out")
        } catch StandinRequestError.timedOut(let path) {
            precondition(path == "/slow")
        }
        precondition(
            StandinRequestURLProtocol.cancelled.wait(timeout: .now() + 1) == .success,
            "A timed-out request must be cancelled"
        )

        print("Stand-in requests: all checks passed")
    }
}

private final class StandinRequestURLProtocol: URLProtocol, @unchecked Sendable {
    static let started = DispatchSemaphore(value: 0)
    static let cancelled = DispatchSemaphore(value: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.url?.path == "/slow" {
            Self.started.signal()
            return
        }
        if request.url?.path == "/transport" {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let rejected = request.url?.path == "/error"
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: rejected ? 500 : 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/plain"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((rejected ? "fixture rejected" : "ready").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url?.path == "/slow" { Self.cancelled.signal() }
    }
}
