// Runs without UIKit:
// swiftc TakesPhone/Private/ArticleRenderState.swift tests/ArticleRenderStateTests.swift.
@main
struct ArticleRenderStateTests {
    static func main() {
        var state = ArticleRenderState()
        let payload = "same blocks and head"

        state.loadingDocument()
        precondition(!state.shouldRender(payload), "A document must wait until it is ready")
        state.documentReady()
        precondition(state.shouldRender(payload), "A ready document must receive its first render")
        precondition(!state.shouldRender(payload), "One document must not render the same payload twice")

        state.loadingDocument()
        state.documentReady()
        precondition(state.shouldRender(payload), "A new document must receive the payload again")
        print("Article render state: all checks passed")
    }
}
