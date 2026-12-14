import AppKit
import Testing
@testable import Takes

// Regression (2026-09-27): Space, C and ←/→ beeped while a video was on the stage. A read-only
// text view (script, style guide) held focus, counted as "typing", and the key went on to a view
// that could not use it.

@MainActor
struct KeysTests {
    let video = KeyContext(hasPreview: true, videoOnStage: true, canComment: true, hasPlayer: true)

    @Test func editableTextIsTyping() {
        #expect(KeyRouter.isTyping(NSTextView()))
        #expect(!KeyRouter.isTyping(nil))
        #expect(!KeyRouter.isTyping(NSView()))
    }

    @Test func videoShortcutsAreTakenWhenNotTyping() {
        #expect(KeyRouter.action(key: Key.space, modifiers: [], video) == .playPause)
        #expect(KeyRouter.action(key: Key.c, modifiers: [], video) == .toggleComment)
        #expect(KeyRouter.action(key: Key.s, modifiers: [], video) == .saveFrame)
        #expect(KeyRouter.action(key: Key.left, modifiers: [], video) == .nudge(-1, frame: true))
        #expect(KeyRouter.action(key: Key.right, modifiers: [], video) == .nudge(1, frame: true))
        #expect(KeyRouter.action(key: Key.right, modifiers: .shift, video) == .nudge(1, frame: false))
        // Arrow keys carry these flags from the hardware; they must not block the shortcut.
        #expect(KeyRouter.action(key: Key.left, modifiers: [.function, .numericPad], video) == .nudge(-1, frame: true))
    }

    @Test func readOnlyFocusStillPlaysTheVideo() {
        let t = NSTextView()
        t.isEditable = false
        var c = video
        c.typing = KeyRouter.isTyping(t)
        for key in [Key.space, Key.c, Key.left, Key.right] {
            #expect(KeyRouter.action(key: key, modifiers: [], c) != nil, "key \(key) would beep")
        }
        // Read-only text is not typing.
        #expect(!KeyRouter.isTyping(t))
    }

    @Test func videoWithoutPlayerYetStillTakesSpace() {
        var c = video
        c.hasPlayer = false
        for key in [Key.space, Key.left, Key.right] {
            #expect(KeyRouter.action(key: key, modifiers: [], c) != nil, "key \(key) would beep")
        }
    }

    @Test func audioOnStagePlays() {
        let audio = KeyContext(hasPreview: true, hasPlayer: true)
        #expect(KeyRouter.action(key: Key.space, modifiers: [], audio) == .playPause)
    }

    @Test func typingKeepsKeysForTheField() {
        var c = video
        c.typing = true
        for key in [Key.space, Key.c, Key.s, Key.left, Key.right] {
            #expect(KeyRouter.action(key: key, modifiers: [], c) == nil)
        }
    }

    @Test func stillOnStage() {
        let still = KeyContext(hasPreview: true, canComment: true)
        #expect(KeyRouter.action(key: Key.c, modifiers: [], still) == .toggleComment)
        #expect(KeyRouter.action(key: Key.space, modifiers: [], still) == nil)
    }

    @Test func commandKeysPassThrough() {
        #expect(KeyRouter.action(key: Key.c, modifiers: .command, video) == nil)
    }

    @Test func captureShortcutsAreNativeAndLeaveTheModsEscapeChordAvailable() {
        #expect(KeyRouter.captureShortcut(character: "r", key: 15, modifiers: .command, countdown: false) == .record)
        #expect(KeyRouter.captureShortcut(character: "r", key: 15, modifiers: [.command, .option], countdown: false) == .screenPill)
        #expect(KeyRouter.captureShortcut(character: "r", key: 15, modifiers: [.command, .shift], countdown: false) == nil)
        #expect(KeyRouter.captureShortcut(character: nil, key: Key.escape, modifiers: [], countdown: true) == .record)
        #expect(KeyRouter.captureShortcut(character: nil, key: Key.escape, modifiers: [.control, .option, .shift], countdown: true) == nil)
    }

    @Test func recording() {
        let rec = KeyContext(recording: true)
        #expect(KeyRouter.action(key: Key.space, modifiers: [], rec) == .toggleScroll)
        #expect(KeyRouter.action(key: Key.up, modifiers: [], rec) == .speed(10))
        #expect(KeyRouter.action(key: Key.escape, modifiers: [], KeyContext(countdown: true)) == .toggleRecord)
    }
}

// Esc must not take a full-screen window out of full screen (2026-10-05). The guard swaps
// NSWindow's cancelOperation; a normal window and every other responder keep the original.
@MainActor
struct FullScreenEscapeTests {
    final class Spy: NSView {
        var cancelled = false
        override func cancelOperation(_ sender: Any?) { cancelled = true }
    }

    @Test func otherRespondersStillGetEscape() {
        _ = NSWindow.keepFullScreenOnEscape
        let v = Spy()
        v.cancelOperation(nil)
        #expect(v.cancelled)
        let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        w.cancelOperation(nil)  // the original runs without a crash on a window that is not full screen
        #expect(!w.styleMask.contains(.fullScreen))
    }
}
