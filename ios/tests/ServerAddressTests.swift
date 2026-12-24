import Foundation

// Runs without UIKit: swiftc TakesPhone/APIContract.swift TakesPhone/ServerAddress.swift tests/ServerAddressTests.swift.
@main
struct ServerAddressTests {
    static func main() {
        precondition(ServerAddress.url("https://mac.x.test:8444")?.host == "mac.x.test")
        precondition(ServerAddress.url("http://127.0.0.1:8797")?.port == 8797)

        // What people type.
        precondition(ServerAddress.url("studio.tail1.ts.net")?.absoluteString == "https://studio.tail1.ts.net:8444")
        precondition(ServerAddress.url(" studio.tail1.ts.net:8444/ ")?.absoluteString == "https://studio.tail1.ts.net:8444")
        precondition(ServerAddress.url("https://studio.tail1.ts.net")?.port == 8444)
        precondition(ServerAddress.url("mac.x.test:8444")?.absoluteString == "https://mac.x.test:8444")

        precondition(ServerAddress.url("http://[") == nil, "Reject malformed saved addresses")
        precondition(ServerAddress.url("") == nil)
        precondition(ServerAddress.url("my mac") == nil)
        precondition(ServerAddress.url("studio") == nil)
        precondition(ServerAddress.url("ftp://mac.x.test") == nil)

        // The code on the Mac.
        let good = "takes-phone://pair?to=https://studio.tail1.ts.net:8444&key=a-_b"
        precondition(PairLink.read(good) == PairLink(server: "https://studio.tail1.ts.net:8444", key: "a-_b"))
        for bad in ["https://example.com", "takes-phone://pair?to=https://studio.tail1.ts.net:8444", "WIFI:S:x;;",
                    "takes-phone://pair?to=https://evil.example.com&key=a", "takes-phone://pair?to=http://studio.tail1.ts.net&key=a",
                    "takes-phone://pair?to=https://ts.net.evil.com&key=a", "takes-phone://other?to=https://a.ts.net&key=a"] {
            precondition(PairLink.read(bad) == nil, bad)
        }

        // Each cause says its own thing.
        precondition(PairProblem.say(URLError(.cannotFindHost)).contains("Tailscale"))
        precondition(PairProblem.say(URLError(.timedOut)).contains("awake"))
        precondition(PairProblem.say(URLError(.notConnectedToInternet)).contains("offline"))
        precondition(PairProblem.say(APIError(status: 502, message: "")).contains("Open Takes"))
        precondition(PairProblem.say(APIError(status: 403, message: "Not allowed on the Mac")) == "Not allowed on the Mac")
        precondition(PairProblem.say(APIError(status: 503, message: "Takes cannot see your Tailscale login yet.")).contains("login"))
        print("Server address: all checks passed")
    }
}
