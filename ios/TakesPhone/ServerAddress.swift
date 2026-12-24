import Foundation

enum ServerAddress {
    /// `tailscale serve` puts Takes on this port of the Mac.
    static let port = 8444

    /// The Mac's address from what someone types: "studio.tail1234.ts.net" is enough (2026-12-22).
    /// Before, it wanted https:// and :8444, and said only "Enter a valid Mac address".
    static func url(_ value: String) -> URL? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.contains("://") { text = "https://" + text }
        guard var c = URLComponents(string: text),
              let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, host.contains(".") || host == "localhost" else { return nil }
        if c.port == nil, host.lowercased().hasSuffix(".ts.net") { c.port = port }
        return c.url
    }
}

/// What the code on the Mac holds (PhoneServer.link there): its address and a key for one phone.
struct PairLink: Equatable {
    var server: String
    var key: String

    static func read(_ text: String) -> PairLink? {
        guard let c = URLComponents(string: text), c.scheme == "takes-phone", c.host == "pair",
              let to = c.queryItems?.first(where: { $0.name == "to" })?.value,
              let key = c.queryItems?.first(where: { $0.name == "key" })?.value, !key.isEmpty,
              // Only a Mac on a tailnet, over HTTPS: a stranger's code must not send this phone to any site.
              let url = ServerAddress.url(to), url.scheme == "https", url.host?.lowercased().hasSuffix(".ts.net") == true
        else { return nil }
        return PairLink(server: url.absoluteString, key: key)
    }
}

/// Why the Mac did not answer, in words that say what to do (2026-12-22).
enum PairProblem {
    static func say(_ error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .dataNotAllowed:
                return "This iPhone is offline."
            case .cannotFindHost, .dnsLookupFailed:
                return "This iPhone cannot find that Mac. Open Tailscale here, turn it on, and use the same sign-in as on your Mac."
            case .timedOut, .cannotConnectToHost, .networkConnectionLost:
                return "Your Mac does not answer. Check that it is awake and that Takes is open."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "The line to your Mac is not secure yet. In Takes on the Mac, open Settings, iPhone, and check what it says."
            default: break
            }
        }
        if let e = error as? APIError {
            // `tailscale serve` answers for the Mac, but nothing is behind it.
            if [502, 503, 504].contains(e.status), !e.message.contains("Tailscale") {
                return "Your Mac is there, but Takes does not answer. Open Takes and turn on iPhone in its Settings."
            }
            if e.status == 404 { return "That address is not Takes. Compare it with Settings, iPhone in Takes on your Mac." }
            return e.message
        }
        return error.localizedDescription
    }
}
