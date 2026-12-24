import Foundation
import Testing
@testable import Takes

/// The phone gate without demo mode: every other phone test skips it (audit #9, 2026-10-11).
struct PhoneGateTests {
    private func library() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "gate-\(UUID().uuidString)")
        let s = root.appending(path: "P/2026-10-11-a")
        try FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: s.appending(path: "session.json"))
        return root
    }

    private func ask(_ path: String, login: String?, token: String? = nil, query: [String: String] = [:]) -> PhoneRequest {
        var r = PhoneRequest(method: "GET", path: path, query: query)
        if let login { r.headers["tailscale-user-login"] = login }
        if let token { r.headers["authorization"] = "Bearer \(token)" }
        return r
    }

    @Test func aForgedHeaderGetsNothingWhileTheLoginIsUnknown() throws {
        let server = PhoneServer(root: try library())
        #expect(server.gate(ask("/api/ping", login: "anyone@x.com"), needsToken: false)?.status == 503)
        #expect(server.gate(ask("/api/sessions", login: "anyone@x.com"))?.status == 401)
    }

    @Test func aPairedPhoneStillGetsInWhileTheLoginIsUnknown() throws {
        let server = PhoneServer(root: try library(), tokens: ["good"])
        #expect(server.gate(ask("/api/sessions", login: "me@x.com", token: "good")) == nil)
    }

    @Test func anotherLoginIsRefused() throws {
        let server = PhoneServer(root: try library(), login: "me@x.com", tokens: ["good"])
        #expect(server.gate(ask("/api/sessions", login: "them@x.com", token: "good"))?.status == 403)
        #expect(server.gate(ask("/api/ping", login: "them@x.com"), needsToken: false)?.status == 403)
        #expect(server.gate(ask("/api/ping", login: "ME@x.com"), needsToken: false) == nil)
        #expect(server.gate(ask("/api/sessions", login: nil, token: "good"))?.status == 403)
    }

    @Test func anUnpairedTokenGets401() async throws {
        let server = PhoneServer(root: try library(), login: "me@x.com", tokens: ["good"])
        #expect(server.gate(ask("/api/sessions", login: "me@x.com", token: "bad"))?.status == 401)
        #expect(server.gate(ask("/api/sessions", login: "me@x.com"))?.status == 401)
        guard case .json(_, 401) = await server.respond(ask("/api/sessions", login: "me@x.com", token: "bad")) else {
            Issue.record("an unpaired token got an answer"); return
        }
    }

    @Test func aSymlinkCannotLeaveTheLibrary() throws {
        let root = try library()
        let outside = FileManager.default.temporaryDirectory.appending(path: "gate-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appending(path: "secret.txt"))
        let link = root.appending(path: "P/2026-10-11-a/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let server = PhoneServer(root: root)
        #expect(server.inLibrary(link.appending(path: "secret.txt").path) == nil)
        #expect(server.inLibrary(root.appending(path: "P/../../x").path) == nil)
        #expect(server.inLibrary(root.appending(path: "P/2026-10-11-a/session.json").path) != nil)
    }

    @Test func anEncodedDotDotSessionIsRefused() throws {
        let server = PhoneServer(root: try library())
        let r = try #require(PhoneRequest.parse(head: "GET /api/session?id=P%2F..%2F..%2Fx HTTP/1.1\r\nHost: m"))
        #expect(r.query["id"] == "P/../../x")
        #expect(server.session(r.query["id"]) == nil)
        #expect(server.session("P/2026-10-11-a") != nil)
    }

    // MARK: Access (2026-12-22)

    private func post(_ path: String, _ body: [String: String], token: String? = nil) throws -> PhoneRequest {
        var r = ask(path, login: "me@x.com", token: token)
        r.method = "POST"
        r.body = try JSONEncoder().encode(body)
        return r
    }

    private func status(_ r: PhoneResponse) -> Int? { if case .json(_, let s) = r { s } else { nil } }

    @Test func theCodePairsOnePhoneOnce() async throws {
        let server = PhoneServer(root: try library(), login: "me@x.com")
        let key = server.newInvite()
        guard case .json(let data, 200) = await server.respond(try post("/api/pair", ["name": "A", "key": key])) else {
            Issue.record("the code did not pair"); return
        }
        let token = try #require(try JSONDecoder().decode([String: String].self, from: data)["token"])
        #expect(server.gate(ask("/api/sessions", login: "me@x.com", token: token)) == nil)
        #expect(server.paired.map(\.name) == ["A"])
        #expect(status(await server.respond(try post("/api/pair", ["name": "B", "key": key]))) == 403, "a used code")
        #expect(server.paired.count == 1)
    }

    @Test func anOldOrReplacedCodeIsWorthNothing() throws {
        let server = PhoneServer(root: try library(), login: "me@x.com")
        let old = server.newInvite()
        #expect(!server.redeem(old, now: Date().addingTimeInterval(301)))
        let first = server.newInvite(), second = server.newInvite()
        #expect(!server.redeem(first))
        #expect(!server.redeem("") && !server.redeem("x"))
        #expect(server.redeem(second))
    }

    @Test func theCodeDoesNotLetAnotherLoginIn() async throws {
        let server = PhoneServer(root: try library(), login: "me@x.com")
        var r = try post("/api/pair", ["name": "A", "key": server.newInvite()])
        r.headers["tailscale-user-login"] = "them@x.com"
        #expect(status(await server.respond(r)) == 403)
        #expect(server.paired.isEmpty)
    }

    @Test func aPhoneThatForgetsTheMacIsForgottenHere() async throws {
        let server = PhoneServer(root: try library(), login: "me@x.com", tokens: ["one", "two"])
        #expect(status(await server.respond(try post("/api/unpair", [:], token: "one"))) == 200)
        #expect(server.gate(ask("/api/sessions", login: "me@x.com", token: "one"))?.status == 401)
        #expect(server.gate(ask("/api/sessions", login: "me@x.com", token: "two")) == nil, "the other phone stays")
    }

    @Test func theLinkCarriesTheAddressAndTheCode() throws {
        let c = try #require(URLComponents(string: PhoneServer.link(address: "https://mac.tail1.ts.net:8444", key: "a-_b")))
        #expect(c.scheme == "takes-phone" && c.host == "pair")
        #expect(c.queryItems?.first { $0.name == "to" }?.value == "https://mac.tail1.ts.net:8444")
        #expect(c.queryItems?.first { $0.name == "key" }?.value == "a-_b")
    }

    @Test func tailscaleSaysWhatIsMissing() {
        func read(_ s: String?, installed: Bool = true) -> Tailscale.State {
            .read(s.map { Data($0.utf8) }, https: 8444, installed: installed)
        }
        #expect(read(nil, installed: false) == .missing)
        #expect(read(nil) == .signedOut)
        #expect(read(#"{"BackendState":"NeedsLogin","Self":{"DNSName":""}}"#) == .signedOut)
        #expect(read(#"{"BackendState":"Running","Self":{"DNSName":"mac.t.ts.net."},"CertDomains":null}"#) == .noHTTPS)
        #expect(read(#"{"BackendState":"Running","CertDomains":["mac.t.ts.net"],"Self":{"DNSName":"mac.t.ts.net.","UserID":7},"User":{"7":{"LoginName":"me@x.com"}}}"#)
                == .ready(address: "https://mac.t.ts.net:8444", login: "me@x.com"))
    }

    @Test func onlyOurOwnServeEntryCounts() {
        func serves(_ s: String) -> Bool { Tailscale.serves(Data(s.utf8), https: 8444, to: 8796) }
        #expect(serves(#"{"Web":{"mac.t.ts.net:8444":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8796"}}}}}"#))
        #expect(!serves(#"{"Web":{"mac.t.ts.net:8444":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}"#), "another tool's entry")
        #expect(!serves(#"{"Web":{"mac.t.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8796"}}}}}"#), "another port")
        #expect(!serves("{}"))
    }

    // MARK: A broken request

    @Test func aChunkSizeBelowZeroIsBroken() {
        var d = ChunkedDecoder()
        #expect(d.feed(Data("-5\r\nhello\r\n".utf8)).isEmpty)
        #expect(d.broken && d.done)
    }

    /// Sends raw bytes to a live server and reads the first line of the answer.
    private func raw(_ text: String, _ server: PhoneServer) throws -> String {
        let l = PhoneListener(handler: server)
        try l.start(port: 0)
        defer { l.stop() }
        for _ in 0..<100 where (l.port ?? 0) == 0 { usleep(20_000) }
        let port = try #require(l.port)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var wait = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try #require(ok == 0)
        _ = text.withCString { send(fd, $0, strlen($0), 0) }
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = recv(fd, &buffer, buffer.count, 0)
        return String(decoding: buffer.prefix(max(0, n)), as: UTF8.self).components(separatedBy: "\r\n")[0]
    }

    @Test func aLengthBelowZeroIsRefused() throws {
        let server = PhoneServer(root: try library(), login: "me@x.com")
        #expect(try raw("POST /api/ping HTTP/1.1\r\nContent-Length: -5\r\n\r\nhello", server) == "HTTP/1.1 400 Bad Request")
        #expect(try raw("POST /api/ping HTTP/1.1\r\nContent-Length: x\r\n\r\nhello", server) == "HTTP/1.1 400 Bad Request")
        #expect(try raw("GET /api/ping HTTP/1.1\r\n\r\n", server) == "HTTP/1.1 403 Forbidden")
    }
}
