import Foundation

/// A reply's text as blocks to draw: headings, lists, tables, code and quotes showed as raw
/// markdown on the phone (2026-12-22). The Mac's rules (ChatRefs.blocks). No UIKit:
/// tests/ReplyBlocksTests.swift compiles this file alone.
enum ReplyBlock: Equatable {
    case text(String)
    case heading(Int, String)
    case list([Item])
    case table([[String]])
    case code(String)
    case quote(String)
    case rule
    /// A line that is only a file: it shows as its picture.
    case file(String)

    struct Item: Equatable {
        var depth: Int
        /// "1." in a numbered list. Nil: a bullet.
        var mark: String?
        var text: String
    }
}

enum ReplyBlocks {
    private static let fileTypes: Set<String> = ["mp4", "mov", "png", "jpg", "jpeg", "m4a", "wav", "mp3", "aac", "md", "gif", "webp", "heic"]

    static func parse(_ text: String) -> [ReplyBlock] {
        let lines = text.components(separatedBy: "\n")
        var out: [ReplyBlock] = []
        var para: [String] = []
        var items: [ReplyBlock.Item] = []
        func flush() {
            if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] }
            if !items.isEmpty { out.append(.list(items)); items = [] }
        }
        func bare(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
        var i = 0
        while i < lines.count {
            let line = lines[i], t = bare(line)
            if t.isEmpty { flush(); i += 1; continue }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                var j = i + 1
                while j < lines.count, !bare(lines[j]).hasPrefix(String(t.prefix(3))) { j += 1 }
                out.append(.code(lines[(i + 1)..<min(max(j, i + 1), lines.count)].joined(separator: "\n")))
                i = j + 1; continue
            }
            if let path = file(t) { flush(); out.append(.file(path)); i += 1; continue }
            let hashes = t.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), t.dropFirst(hashes).first == " " {
                flush()
                out.append(.heading(hashes, bare(String(t.dropFirst(hashes)))))
                i += 1; continue
            }
            if t.count >= 3, let c = t.first, "-*_".contains(c), t.allSatisfy({ $0 == c || $0 == " " }), t.filter({ $0 == c }).count >= 3 {
                flush(); out.append(.rule); i += 1; continue
            }
            if t.hasPrefix("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                flush()
                var rows = [cells(t)]
                var j = i + 2
                while j < lines.count, bare(lines[j]).hasPrefix("|") { rows.append(cells(bare(lines[j]))); j += 1 }
                let width = rows.map(\.count).max() ?? 0
                out.append(.table(rows.map { $0 + Array(repeating: "", count: width - $0.count) }))
                i = j; continue
            }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, bare(lines[i]).hasPrefix(">") { q.append(bare(String(bare(lines[i]).dropFirst()))); i += 1 }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if let item = item(line) {
                if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] }
                items.append(item)
                i += 1; continue
            }
            // A line under a list item belongs to that item.
            if !items.isEmpty { items[items.count - 1].text += " " + t; i += 1; continue }
            para.append(line)
            i += 1
        }
        flush()
        return out
    }

    /// The path when a line is only that: in a bullet, backticks, angle brackets or a markdown link too.
    static func file(_ line: String) -> String? {
        var s = line.trimmingCharacters(in: .whitespaces)
        for bullet in ["- ", "* ", "• "] where s.hasPrefix(bullet) { s = String(s.dropFirst(bullet.count)) }
        if s.hasPrefix("["), s.hasSuffix(")"), let mid = s.range(of: "](") { s = String(s[mid.upperBound...].dropLast()) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "`<> "))
        guard s.hasPrefix("/"), !s.contains(" ") || s.contains("/Movies/"),
              fileTypes.contains((s as NSString).pathExtension.lowercased()) else { return nil }
        return s
    }

    /// A message you sent, without the lines that only name its files: those show as pictures.
    static func sent(_ text: String) -> (words: String, files: [String]) {
        var words: [String] = [], files: [String] = []
        for line in text.components(separatedBy: "\n") {
            if let f = file(line) { files.append(f) } else { words.append(line) }
        }
        guard !files.isEmpty else { return (text.trimmingCharacters(in: .whitespacesAndNewlines), []) }
        // The phone's own headings over them (ChatView.send).
        words.removeAll { ["I sent you these from my phone:", "From my phone:"].contains($0.trimmingCharacters(in: .whitespaces)) }
        return (words.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), files)
    }

    static func item(_ line: String) -> ReplyBlock.Item? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let t = line.trimmingCharacters(in: .whitespaces)
        let depth = min(indent / 2, 4)
        for b in ["- ", "* ", "• ", "+ "] where t.hasPrefix(b) {
            return .init(depth: depth, mark: nil, text: String(t.dropFirst(b.count)).trimmingCharacters(in: .whitespaces))
        }
        let digits = t.prefix { $0.isNumber }
        let rest = t.dropFirst(digits.count)
        guard (1...3).contains(digits.count), let dot = rest.first, dot == "." || dot == ")", rest.dropFirst().first == " " else { return nil }
        return .init(depth: depth, mark: digits + ".", text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: ".contains($0) }
    }

    static func cells(_ row: String) -> [String] {
        var t = Substring(row.trimmingCharacters(in: .whitespaces))
        if t.hasPrefix("|") { t = t.dropFirst() }
        if t.hasSuffix("|") { t = t.dropLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
