import XCTest

/// Home, the Mac's start page on the phone (2026-12-22): ask, get an answer with the videos it ranks,
/// pick a video when the Mac asks which one, and the posting goal. Then the chat's new parts: renders
/// that run, Continue, Stop with messages waiting, and replies with headings, lists and tables.
@MainActor final class HomeTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        try freshStandin()
    }

    private var server: String { ProcessInfo.processInfo.environment["TAKES_SERVER"] ?? "http://127.0.0.1:8797" }

    private func open(_ fixtures: String..., dark: Bool = false) -> XCUIApplication {
        for f in fixtures { XCTAssertTrue(standinAnswers(server: server, path: f), f) }
        let app = XCUIApplication()
        app.launchEnvironment["TAKES_SERVER"] = server
        app.launchArguments += ["-chatDraft.Tests/offline-video", ""]
        if dark { app.launchArguments += ["-lookMode", "dark"] }
        app.launch()
        app.buttons["Connect"].tapWhenReady()
        XCTAssertTrue(app.buttons.matching(identifier: "session-row").firstMatch.waitForExistence(timeout: 15), "the videos list")
        return app
    }

    private func field(_ app: XCUIApplication) -> XCUIElement {
        let f = app.descendants(matching: .any).matching(NSPredicate(format:
            "(elementType == %d OR elementType == %d) AND identifier == 'home-field'",
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 8), "Home's field")
        return f
    }

    private func logged(_ words: String) -> Bool {
        eventually(timeout: 8, every: 0.5) {
            guard let d = try? Data(contentsOf: URL(string: self.server + "/test/log")!) else { return false }
            return String(decoding: d, as: UTF8.self).contains(words)
        }
    }

    private func has(_ app: XCUIApplication, _ words: String, timeout: TimeInterval = 10) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.waitForExistence(timeout: timeout)
    }

    func testAskAndAnswer() throws {
        for dark in [false, true] {
            try freshStandin()
            let app = open("/test/screens", "/test/camp", dark: dark)
            let side = dark ? "dark" : "light"
            XCTAssertTrue(has(app, "What’s on your mind?"))
            app.settle(timeout: 1)
            shot(app, "home-1-top-\(side)")
            field(app).tap()
            app.settle(timeout: 1)
            shot(app, "home-2-field-\(side)")
            app.typeText("Which video did best?")
            app.buttons["Send to Takes"].tap()
            XCTAssertTrue(has(app, "Getting the performance"), "the step in plain words")
            shot(app, "home-3-working-\(side)")
            let card = app.buttons.matching(identifier: "home-card").firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10), "a card for the video")
            XCTAssertTrue(has(app, "people stayed for the numbers"))
            app.settle(timeout: 1)
            shot(app, "home-4-answer-\(side)")
            app.buttons["Script a follow-up"].tapWhenReady()
            XCTAssertTrue(logged("Script a follow-up"))
            app.terminate()
        }
    }

    func testWhichVideoThenItOpens() {
        let app = open("/test/screens")
        field(app).tap()
        app.typeText("Write the post for the shop")
        app.buttons["Send to Takes"].tap()
        let option = app.buttons.matching(identifier: "home-option").firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        app.settle(timeout: 1)
        shot(app, "home-5-which")
        option.tap()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout: 10), "the video it chose")
        app.settle(timeout: 2)
        shot(app, "home-6-opened")
    }

    func testAMessageThatDoesNotGoStaysInTheBox() {
        let app = open("/test/screens")
        field(app).tap()
        app.typeText("nothing works")
        app.buttons["Send to Takes"].tap()
        XCTAssertTrue(has(app, "Sign in to Claude on your Mac first."))
        XCTAssertTrue((field(app).value as? String ?? "").contains("nothing works"), "your words are kept")
        shot(app, "home-7-failed")
    }

    func testRepliesJobsAndContinue() throws {
        for dark in [false, true] {
            try freshStandin()
            let app = open("/test/chat/rich?cut=1", dark: dark)
            let side = dark ? "dark" : "light"
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline video'")).firstMatch.tapWhenReady()
            XCTAssertTrue(has(app, "What I changed"))
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '## ' OR label CONTAINS '|---' OR label CONTAINS 'From my phone:'")).firstMatch.exists, "no raw markdown")
            XCTAssertTrue(has(app, "Rendering offline-v3"))
            app.settle(timeout: 2)
            shot(app, "reply-1-bottom-\(side)")
            app.scrollViews["chat-transcript"].swipeDown()
            app.settle(timeout: 1)
            shot(app, "reply-2-top-\(side)")
            if !dark {
                app.buttons["Continue where Takes stopped"].tapWhenReady()
                XCTAssertTrue(logged("/api/chat/continue"))
                XCTAssertTrue(app.buttons["Continue where Takes stopped"].waitForNonExistence(timeout: 5))
            }
            app.buttons["Files"].tapWhenReady()
            XCTAssertTrue(has(app, "On the way"))
            app.settle(timeout: 1)
            shot(app, "files-on-the-way-\(side)")
            app.buttons["Chat"].tapWhenReady()
            // Stop asks once more in place, then the row goes.
            app.buttons["Stop Rendering offline-v3"].tapWhenReady()
            app.buttons["Stop Rendering offline-v3 now"].tapWhenReady()
            XCTAssertTrue(logged("\"action\": \"stop\""))
            XCTAssertTrue(app.buttons["Stop Rendering offline-v3"].waitForNonExistence(timeout: 6))
            app.terminate()
        }
    }

    /// Before, Stop threw away the messages that waited (2026-12-22).
    func testStopGivesTheWaitingMessagesBack() {
        let app = open("/test/chat/busy")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline video'")).firstMatch.tapWhenReady()
        let input = app.descendants(matching: .any).matching(NSPredicate(format:
            "(elementType == %d OR elementType == %d) AND identifier == 'chat-input'",
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        app.typeText("Then add captions")
        app.buttons["Send"].firstMatch.tapWhenReady()
        // The live event brings the waiting message: no new load of the chat.
        XCTAssertTrue(has(app, "Then add captions"))
        app.settle(timeout: 1)
        shot(app, "chat-queue")
        app.buttons["Stop the reply"].firstMatch.tapWhenReady()
        XCTAssertTrue(eventually(timeout: 8, every: 0.5) { (input.value as? String ?? "").contains("Then add captions") }, "it is back in the box")
    }

    /// Published from Takes on Performance opens its video. The tap did nothing before (2026-12-22).
    func testAPublishedPostOpensItsVideo() {
        let app = open("/test/screens")
        app.page("Performance")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '1,056' OR label CONTAINS '1.056'")).firstMatch.tapWhenReady()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout: 10), "the video")
    }

    func testAgentAndModel() {
        let app = open("/test/chat/rich")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Offline video'")).firstMatch.tapWhenReady()
        app.buttons["Conversations"].tapWhenReady()
        app.buttons["Model"].tapWhenReady()
        app.settle(timeout: 1)
        shot(app, "chat-model")
        app.buttons["Sonnet"].tapWhenReady()
        XCTAssertTrue(logged("\"model\": \"sonnet\""))
        XCTAssertTrue(has(app, "Sonnet from your next message"))
    }

    func testPairingScreen() {
        for dark in [false, true] {
            let app = XCUIApplication()
            app.launchEnvironment["TAKES_SERVER"] = ""
            if dark { app.launchArguments += ["-lookMode", "dark"] }
            app.launch()
            XCTAssertTrue(app.buttons["Scan the code"].waitForExistence(timeout: 8))
            app.settle(timeout: 1)
            shot(app, "pair-\(dark ? "dark" : "light")")
            app.buttons["Type the address instead"].tapWhenReady()
            XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 5))
            app.settle(timeout: 1)
            shot(app, "pair-typed-\(dark ? "dark" : "light")")
            app.terminate()
        }
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        writeScreenshot(screenshot, named: name)
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
