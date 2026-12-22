import AppKit
import SwiftUI

/// Keep one text view as the draft grows. A multiline SwiftUI field remeasured an entire
/// pasted script on every key, even though only six lines can be seen (2026-12-21).
struct ChatEditor: NSViewRepresentable {
    let field: ChatField
    let size: CGFloat

    @MainActor final class Link {
        weak var text: Input?
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        let text = Input(frame: scroll.contentView.bounds)
        text.isRichText = false
        text.drawsBackground = false
        text.allowsUndo = true
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        field.link.text = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? Input else { return }
        text.field = field
        if text.pointSize != size {
            text.pointSize = size
            text.font = (Theme.fontsReady ? NSFont(name: "Inter-Regular", size: size) : nil) ?? .systemFont(ofSize: size)
        }
        let ink = Theme.ink
        if text.ink != ink {
            text.ink = ink
            text.textColor = NSColor(ink)
            text.insertionPointColor = NSColor(ink)
        }
        text.setAccessibilityLabel(field.placeholder)
        // Never replace an active composition or disturb selection on an unrelated chat update.
        if !text.hasMarkedText(), text.lastDraft != field.draft {
            text.breakUndoCoalescing()
            text.lastDraft = field.draft
            text.string = field.draft
            let end = NSRange(location: text.string.utf16.count, length: 0)
            text.setSelectedRange(end)
            text.scrollRangeToVisible(end)
            scroll.invalidateIntrinsicContentSize()
        }
        text.tint()
        text.focus(field.focused.wrappedValue)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        (scroll.documentView as? Input)?.field = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, let text = scroll.documentView as? Input,
              let font = text.font, let layout = text.layoutManager, let area = text.textContainer else { return nil }
        let line = ceil(layout.defaultLineHeight(for: font))
        let limit = line * 6
        layout.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: width, height: limit), in: area)
        let height = max(layout.usedRect(for: area).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: min(limit, max(line, ceil(height))))
    }

    final class Input: NSTextView {
        var field: ChatField?
        var lastDraft = ""
        var pointSize: CGFloat = 0
        var ink: Color?
        private var wantsFocus = false
        private var tinted = false

        override func setFrameSize(_ newSize: NSSize) {
            let previous = frame.size
            super.setFrameSize(newSize)
            guard let scroll = enclosingScrollView, previous != newSize else { return }
            // After line six only the document grows. The box and transcript stay put.
            if previous.width != newSize.width || min(previous.height, newSize.height) <= scroll.contentSize.height {
                scroll.invalidateIntrinsicContentSize()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if wantsFocus { focus(true) }
        }

        func focus(_ on: Bool) {
            guard wantsFocus != on || (on && window?.firstResponder !== self) else { return }
            wantsFocus = on
            DispatchQueue.main.async { [weak self] in
                guard let self, self.field != nil, let window = self.window, self.wantsFocus == on else { return }
                if on, window.firstResponder !== self, !self.isHiddenOrHasHiddenAncestor { window.makeFirstResponder(self) }
                if !on, window.firstResponder === self { window.makeFirstResponder(nil) }
            }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            wantsFocus = true
            field?.focused.wrappedValue = true
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            wantsFocus = false
            field?.focused.wrappedValue = false
            return true
        }

        override func didChangeText() {
            super.didChangeText()
            // An AppKit-backed string makes each SwiftUI comparison walk the script one UTF-16
            // character at a time. Copy once here, then share that native Swift buffer.
            var value = string
            value.makeContiguousUTF8()
            lastDraft = value
            field?.draft = value
        }

        /// Drawing attributes never enter the draft or its undo history.
        func tint() {
            let picks = field?.mentions?.picked ?? []
            guard (tinted || !picks.isEmpty), !hasMarkedText(), let layout = layoutManager else { return }
            let all = NSRange(location: 0, length: lastDraft.utf16.count)
            if tinted {
                layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
                layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            }
            tinted = !picks.isEmpty
            guard tinted else { return }
            let colours: [NSAttributedString.Key: Any] = [.backgroundColor: NSColor(Theme.accentSoft),
                                                          .foregroundColor: NSColor(Theme.accentInk)]
            for range in Mentions.ranges(of: picks.map(\.token), in: lastDraft) {
                layout.addTemporaryAttributes(colours, forCharacterRange: NSRange(range, in: lastDraft))
            }
        }

        override func paste(_ sender: Any?) {
            if field?.paste?() != true { super.paste(sender) }
        }

        override func keyDown(with event: NSEvent) {
            guard let field, !hasMarkedText() else { super.keyDown(with: event); return }
            let key = event.keyCode, flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let enter = key == 36 || key == 76
            if flags.isEmpty, let picker = field.mentions {
                if key == 51, !picker.picked.isEmpty, selectedRange().length == 0 {
                    let end = selectedRange().location
                    let before = (string as NSString).substring(to: end)
                    if let token = picker.picked.map(\.token).filter({ before.hasSuffix($0) }).max(by: { $0.count < $1.count }) {
                        insertText("", replacementRange: NSRange(location: end - token.utf16.count, length: token.utf16.count))
                        return
                    }
                }
                if enter || key == 48 || key == Key.up || key == Key.down || key == Key.escape {
                    let rows = picker.rows(string)
                    if !rows.isEmpty {
                        let lit = min(picker.lit, rows.count - 1)
                        switch key {
                        case Key.up: picker.lit = (lit - 1 + rows.count) % rows.count
                        case Key.down: picker.lit = (lit + 1) % rows.count
                        case Key.escape: picker.shut = string
                        default: field.pick(rows[lit], picker)
                        }
                        return
                    }
                    if picker.loading(string) {
                        if key == Key.escape { picker.shut = string }
                        return
                    }
                }
            }
            if key == Key.escape {
                if field.dictation.active || field.dictation.starting { field.dictation.cancel(); return }
                if field.running { field.stop(); return }
                if let escape = field.escape { escape(); return }
            }
            if enter {
                if flags.contains(.command), field.running, field.canSend || field.dictation.active, field.steer != nil {
                    field.submit(steering: true); return
                }
                if flags.isEmpty, field.sends { field.submit(); return }
                if flags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil); return }
            }
            super.keyDown(with: event)
        }
    }
}
