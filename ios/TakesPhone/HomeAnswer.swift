import Foundation

/// An answer on Home in its parts, as the Mac's StartAnswer.split (Start.swift): the words, a
/// picture card for each video or post it ranks, and the next steps to tap. No UIKit:
/// tests/HomeAnswerTests.swift compiles this file alone.
struct HomeAnswer: Equatable {
    struct Card: Equatable, Hashable {
        let rank: Int
        /// The session's folder, or a file in it. Nil: a post with no session.
        let path: String?
        /// The post's title when there is no path.
        let title: String
        /// The number that matters: "1,056 views".
        let label: String

        /// The label in two: the number, big, and its unit.
        var parts: (number: String, unit: String) {
            guard let cut = label.firstIndex(of: " "), label.first?.isNumber == true else { return ("", label) }
            return (String(label[..<cut]), String(label[label.index(after: cut)...]))
        }
    }

    var words = ""
    var cards: [Card] = []
    var next: [String] = []

    init(_ text: String) {
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            var s = line.trimmingCharacters(in: .whitespaces)
            for bullet in ["- ", "* ", "• "] where s.hasPrefix(bullet) { s = String(s.dropFirst(bullet.count)) }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            let low = s.lowercased()
            if low.hasPrefix("card:") {
                // With no "|" the number is not there (yet: the reply may still come in).
                let bar = s.lastIndex(of: "|")
                let name = s[s.index(s.startIndex, offsetBy: 5)..<(bar ?? s.endIndex)].trimmingCharacters(in: .whitespaces)
                let label = bar.map { s[s.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? ""
                guard !name.isEmpty, cards.count < 3 else { continue }
                let path = name.hasPrefix("/") || name.hasPrefix("~/")
                cards.append(Card(rank: cards.count + 1, path: path ? name : nil,
                                  title: path ? "" : name.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")), label: label))
            } else if low.hasPrefix("scene:"), !cards.isEmpty {
                // The Mac plays the video beside the chat and lists its scenes there.
                continue
            } else if low.hasPrefix("next:") {
                next = Array(s.dropFirst(5).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.prefix(2))
            } else {
                lines.append(line)
            }
        }
        words = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The session a card's path is, or is in. `ids`: "<Project>/<folder>", as the Mac names them.
    static func session(of path: String, in ids: [String]) -> String? {
        let p = path.hasSuffix("/") ? path : path + "/"
        // The longest: "A/one" must not win over "A/one/…" of another session with a longer id.
        return ids.filter { p.contains("/" + $0 + "/") }.max { $0.count < $1.count }
    }
}

/// "@" and what follows it at the end of a box, while a name is typed: which videos it offers.
enum HomeTags {
    /// The videos whose "@Title" is in the text. Longest first, so "@Demo" is not found inside "@Demo day".
    static func used(_ text: String, titles: [(id: String, title: String)]) -> [String] {
        var rest = text
        var out: [String] = []
        for v in titles.sorted(by: { $0.title.count > $1.title.count }) {
            guard let r = rest.range(of: "@" + v.title) else { continue }
            if r.upperBound < rest.endIndex, rest[r.upperBound].isLetter || rest[r.upperBound].isNumber { continue }
            rest.replaceSubrange(r, with: " ")
            out.append(v.id)
        }
        return out
    }
}
