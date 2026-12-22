import AVFoundation
import SwiftUI
import Testing
@testable import Takes

@MainActor
@Suite struct DictationTests {
    private final class Speech: Listener {
        let feed: @Sendable (AVAudioPCMBuffer) -> Void = { _ in }
        var last: () -> Void = {}
        var finishes = 0
        func finish() async {
            finishes += 1
            last()
        }
        func cancel() {}
    }

    @Test(arguments: [false, true]) func sendUsesFinalWordsEvenWhenTheFieldStartedEmpty(steer: Bool) async throws {
        let mic = Dictation(), speech = Speech()
        var draft = "", sent: [String] = []
        let binding = Binding(get: { draft }, set: { draft = $0 })
        mic.attach(speech, to: binding)
        speech.last = { mic.receive("Do not publish it.") }
        let field = ChatField(draft: binding, focused: .constant(true), dictation: mic,
                              placeholder: "", running: steer, canSend: false,
                              send: { sent.append(draft); draft = "" }, stop: {},
                              steer: { sent.append("now: " + draft); draft = "" })
        let host = NSHostingView(rootView: field.frame(width: 440, height: 88))
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 440, height: 88),
                           styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = host
        defer { win.contentView = nil }
        let deadline = ContinuousClock.now + .seconds(10)
        while !(win.firstResponder is ChatEditor.Input), ContinuousClock.now < deadline {
            ChatBench.frame(host)
            await Task.yield()
        }
        let editor = try #require(win.firstResponder as? ChatEditor.Input)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: steer ? .command : [],
            timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        editor.keyDown(with: event)
        while sent.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        ChatBench.frame(host)
        #expect(speech.finishes == 1)
        #expect(sent == [(steer ? "now: " : "") + "Do not publish it."])
        #expect(draft.isEmpty && editor.string.isEmpty)
    }

    @Test func localHintsIncludeVideoNamesWithoutCrowdingOutTakesTerms() {
        let names = (1...140).map { "Project\($0)" }
        let hints = Dictation.localHints(["Figma tutorial", "Raycast demo"] + names)
        #expect(hints.contains("Takes") && hints.contains("HyperFrames"))
        #expect(!hints.contains("Nimo"))
        #expect(hints.contains("Figma") && hints.contains("Raycast"))
        #expect(!hints.contains("Project11"))
        let longTitles = stride(from: 0, to: names.count, by: 10).map { names[$0..<($0 + 10)].joined(separator: " ") }
        #expect(Dictation.localHints(longTitles).count == 100)
    }

    @Test func correctionsReplaceOnlyTheSpokenPartAndCancelRestoresTheDraft() async {
        let mic = Dictation(), speech = Speech()
        var draft = "@Clip  "
        mic.attach(speech, to: Binding(get: { draft }, set: { draft = $0 }))
        mic.receive("Open")
        #expect(draft == "@Clip Open")
        mic.receive("Open the preview")
        #expect(draft == "@Clip Open the preview")
        mic.cancel()
        mic.receive("Too late")
        #expect(draft == "@Clip  ")
    }

    @Test func cancellingDuringFinishPreventsSendAndRestoresText() async {
        let mic = Dictation(), speech = Speech()
        var draft = "Keep this"
        mic.attach(speech, to: Binding(get: { draft }, set: { draft = $0 }))
        mic.receive("draft")
        speech.last = { mic.cancel(); mic.receive("late result") }
        let ready = await mic.stop()
        #expect(!ready && !mic.active)
        #expect(draft == "Keep this")
    }

    @Test func silenceDoesNotSendThePreviousDraft() async {
        let mic = Dictation(), speech = Speech()
        var draft = "Not ready"
        mic.attach(speech, to: Binding(get: { draft }, set: { draft = $0 }))
        let ready = await mic.stop()
        #expect(!ready && mic.problem != nil)
        #expect(draft == "Not ready")
    }

    @Test func lateFinalCannotReplaceANewerDraft() async {
        let mic = Dictation(), speech = Speech()
        var draft = ""
        mic.attach(speech, to: Binding(get: { draft }, set: { draft = $0 }))
        mic.receive("Open it")
        #expect(draft == "Open it")
        speech.last = { draft = "New draft"; mic.receive("Open it now") }
        let ready = await mic.stop()
        #expect(!ready)
        #expect(draft == "New draft")
    }
}
