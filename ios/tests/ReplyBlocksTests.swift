import Foundation

@main struct ReplyBlocksTests {
    static func check(_ ok: Bool, _ what: String) { guard ok else { print("FAILED: \(what)"); exit(1) } }

    static func main() {
        let b = ReplyBlocks.parse("""
        ## What I changed
        The intro is **shorter**.
        Two lines.

        1. Cut the pause
        2. Moved the logo
           to the left

        - one
          - two

        | Clip | Length |
        |---|---:|
        | A | 12 s |
        | B |

        ```
        ffmpeg -i a.mov
        ```
        > Keep it short
        > and calm

        ---
        /Users/x/Movies/Takes/Trips/my video/edits/cut v2.mp4
        """)
        check(b.count == 9, "nine blocks, got \(b.count): \(b)")
        check(b[0] == .heading(2, "What I changed"), "heading")
        check(b[1] == .text("The intro is **shorter**.\nTwo lines."), "text keeps its lines")
        check(b[2] == .list([.init(depth: 0, mark: "1.", text: "Cut the pause"), .init(depth: 0, mark: "2.", text: "Moved the logo to the left")]), "numbers")
        check(b[3] == .list([.init(depth: 0, mark: nil, text: "one"), .init(depth: 1, mark: nil, text: "two")]), "bullets")
        check(b[4] == .table([["Clip", "Length"], ["A", "12 s"], ["B", ""]]), "a short row is filled up")
        check(b[5] == .code("ffmpeg -i a.mov"), "code")
        check(b[6] == .quote("Keep it short\nand calm"), "quote")
        check(b[7] == .rule, "rule")
        check(b[8] == .file("/Users/x/Movies/Takes/Trips/my video/edits/cut v2.mp4"), "file")

        for line in ["- `/a/b.mp4`", "[the cut](/a/b.mp4)", "</a/b.mp4>", "/a/b.mp4"] { check(ReplyBlocks.file(line) == "/a/b.mp4", line) }
        for line in ["See /a/b.mp4", "/a/b", "https://x.com/a.png", "- text"] { check(ReplyBlocks.file(line) == nil, line) }

        // A reply still coming in never crashes on half a block.
        for half in ["```", "```\n", "|a|", "|a|\n|", "#", "-", "1.", ">", "**"] { _ = ReplyBlocks.parse(half) }
        check(ReplyBlocks.parse("- ") .count == 1, "a lone dash")
        check(ReplyBlocks.parse("3 takes. 2 are good") == [.text("3 takes. 2 are good")], "a number is no list")
        check(ReplyBlocks.parse("") == [], "nothing")

        let s = ReplyBlocks.sent("Use this one\n\nFrom my phone:\n/a/b.png")
        check(s.words == "Use this one" && s.files == ["/a/b.png"], "your files")
        check(ReplyBlocks.sent("I sent you these from my phone:\n/a/b.png").words.isEmpty, "only a file")
        check(ReplyBlocks.sent("From my phone: hi").words == "From my phone: hi", "your own words stay")
        print("Reply blocks: all checks passed")
    }
}
