import Foundation

@main struct HomeAnswerTests {
    static func check(_ ok: Bool, _ what: String) {
        guard ok else { print("FAILED: \(what)"); exit(1) }
    }

    static func main() {
        let a = HomeAnswer("""
        Your Berlin vlog did best.

        - card: /Users/x/Movies/Takes/Trips/2026-12-01-berlin | 1,056 views
        card: "How I film" | 300 likes
        scene: 0:06 | Red sail
        next: Script a follow-up | Post it on X | Third
        """)
        check(a.words == "Your Berlin vlog did best.", "only the words show as words")
        check(a.cards.count == 2, "two cards")
        check(a.cards[0].path == "/Users/x/Movies/Takes/Trips/2026-12-01-berlin", "the first card has its folder")
        check(a.cards[0].parts.number == "1,056" && a.cards[0].parts.unit == "views", "its number and unit")
        check(a.cards[1].path == nil && a.cards[1].title == "How I film", "a post with no session keeps its title")
        check(a.next == ["Script a follow-up", "Post it on X"], "two next steps at most")

        // A reply still coming in: the card has no number yet, and nothing breaks.
        check(HomeAnswer("card: /a/b").cards.first?.label == "", "a card with no number yet")
        check(HomeAnswer("Hi.").next.isEmpty, "plain words")

        let ids = ["Trips/berlin", "Trips/berlin-2", "Inbox/one"]
        check(HomeAnswer.session(of: "/U/Takes/Trips/berlin-2/edits/cut-v1.mp4", in: ids) == "Trips/berlin-2", "a file in a session")
        check(HomeAnswer.session(of: "/U/Takes/Trips/berlin", in: ids) == "Trips/berlin", "the folder itself")
        check(HomeAnswer.session(of: "/U/Takes/Gone/x", in: ids) == nil, "a session that is not there")

        let titles = [("a", "Demo"), ("b", "Demo day"), ("c", "Berlin")].map { (id: $0.0, title: $0.1) }
        check(HomeTags.used("Trim @Demo day now", titles: titles) == ["b"], "the longer name wins")
        check(Set(HomeTags.used("@Demo and @Demo day", titles: titles)) == ["a", "b"], "both when both are there")
        check(HomeTags.used("Trim @Demos", titles: titles).isEmpty, "not inside a longer word")
        print("Home answer checks passed")
    }
}
