import AppKit
import SwiftUI

/// A number can be reused. Keep the complete group identity on each displayed control.
struct TakeRowIdentity: Equatable {
    struct File: Equatable {
        let kind: TakeKind
        let file: String
        let startedAt: Date
    }

    let number: Int
    let files: [File]

    init?(number: Int, takes: [Take]) {
        guard !takes.isEmpty, takes.allSatisfy({
            $0.number == number && !$0.file.isEmpty && $0.file != "." && $0.file != ".." && !$0.file.contains("/")
        }), Set(takes.map(\.kind)).count == takes.count, Set(takes.map(\.file)).count == takes.count else { return nil }
        self.number = number
        files = takes.sorted { $0.kind.rawValue < $1.kind.rawValue }.map {
            File(kind: $0.kind, file: $0.file, startedAt: $0.startedAt)
        }
    }

    func matches(_ takes: [Take], onDisk: Bool = false) -> Bool {
        guard let actual = Self(number: number, takes: takes.filter { $0.number == number }),
              actual.files.count == files.count else { return false }
        return zip(files, actual.files).allSatisfy { expected, current in
            guard expected.kind == current.kind, expected.file == current.file else { return false }
            // Store.encoder writes ISO 8601 at whole-second precision.
            return onDisk ? floor(expected.startedAt.timeIntervalSince1970) == current.startedAt.timeIntervalSince1970
                          : expected.startedAt == current.startedAt
        }
    }
}

enum TakeRowPart: String, Codable, CaseIterable {
    case play = "take.play"
    case star = "take.star"
    case trash = "take.trash"
}

struct TakeRowLayout: Equatable {
    enum Lane: String, CaseIterable { case leading, media, trailing }

    let leading: [TakeRowPart]
    let media: [TakeRowPart]
    let trailing: [TakeRowPart]

    static let shipped = TakeRowLayout(leading: [.star], media: [.play], trailing: [.trash])

    init(leading: [TakeRowPart], media: [TakeRowPart], trailing: [TakeRowPart]) {
        self.leading = leading
        self.media = media
        self.trailing = trailing
    }

    init?(overrides: [String: [TakeRowPart]]) {
        let claimed = overrides.values.flatMap { $0 }
        guard overrides.keys.allSatisfy({ Lane(rawValue: $0) != nil }),
              Set(claimed).count == claimed.count else { return nil }
        leading = overrides["leading"] ?? Self.shipped.leading.filter { !claimed.contains($0) }
        media = overrides["media"] ?? Self.shipped.media.filter { !claimed.contains($0) }
        trailing = overrides["trailing"] ?? Self.shipped.trailing.filter { !claimed.contains($0) }
    }
}

struct TakePartKey: Codable, Hashable {
    let part: TakeRowPart
    let number: Int
    let kind: TakeKind?
}

/// The native owner supplies just its current input stamp and lazy builders to the optional plugin.
@MainActor struct TakeRowsScope {
    struct Input: Equatable {
        let owner: UUID
        let session: URL
        let metadata: UInt64
        let preview: URL?
        let epoch: UInt64
        let active: Bool
    }

    let input: Input
    let editing: () -> Bool
    let current: () -> Bool
    let snapshot: (String) -> [String: Any]?
    let original: (TakeRowLayout, @escaping () -> Bool) -> AnyView
    let parts: (Set<TakePartKey>, @escaping () -> Bool) -> [TakePartKey: AnyView]
    var measured: (CGFloat) -> Void = { _ in }
}

/// SwiftUI focus state can lag behind AppKit's field editor during a native layout change.
@MainActor final class TakeNameEditor {
    weak var anchor: NSView?

    func owns(_ control: Any?) -> Bool {
        guard let field = control as? NSTextField, field.isEditable,
              let anchor, let window = anchor.window, field.window === window else { return false }
        let list = anchor.convert(anchor.bounds, to: nil)
        let bounds = field.convert(field.bounds, to: nil)
        return list.contains(CGPoint(x: bounds.midX, y: bounds.midY))
    }

    var hasFocus: Bool {
        guard let editor = anchor?.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        return owns(editor.delegate)
    }

    struct Anchor: NSViewRepresentable {
        let editor: TakeNameEditor

        func makeNSView(context: Context) -> NSView {
            let view = NSView(frame: .zero)
            editor.anchor = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { editor.anchor = view }
    }
}

private struct TakeRowsShotAnchorKey: EnvironmentKey { static let defaultValue: UnitPoint? = nil }
extension EnvironmentValues {
    /// A fixture can pin its viewport to older takes, outside the JS sample.
    var takeRowsShotAnchor: UnitPoint? {
        get { self[TakeRowsShotAnchorKey.self] }
        set { self[TakeRowsShotAnchorKey.self] = newValue }
    }
}
