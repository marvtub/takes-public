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

        print("Stand-in requests: all checks passed")
    }
}

private final class StandinRequestURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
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

    override func stopLoading() {}
}
