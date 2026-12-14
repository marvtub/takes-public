import AppKit
import SwiftUI

/// A board as a picture, drawn offscreen (2026-11-15, design/mods-space-spec.md): a hosting view in
/// a window that is never shown, so nothing takes focus and nothing on screen moves. The picture
/// comes with a frame for each section, rule, room and region, so a script can check the space
/// without reading pixels.
@MainActor enum BoardShooter {
    enum Height {
        /// The board fills a pane of this height (a column with a section that grows).
        case fixed(CGFloat)
        /// The board scrolls: draw as tall as its sections reach, plus this much under the last.
        case content(bottom: CGFloat)
    }

    struct Picture {
        var png: Data
        var frames: [BoardFrame]
        /// The section ids each board offered while it drew.
        var offered: [String: [String]]
        var size: CGSize
        /// False: the frames still moved when the time was up. Not a picture to trust.
        var settled: Bool
        /// The board is taller than the picture may be.
        var clipped: Bool
        var seconds: Double
        var plans: [String: BoardPlan] = [:]
    }

    /// The tallest picture. A board past it is cut, and the answer says so.
    static let maxHeight: CGFloat = 4000

    /// `limit` is the longest wait for the frames to stop moving, per pass.
    static func shoot(_ view: some View, width: CGFloat, height: Height, dark: Bool, limit: Double = 2) async -> Picture? {
        guard !Task.isCancelled else { return nil }
        let start = Date()
        let sink = BoardShotSink()
        func root(_ h: CGFloat) -> AnyView {
            // Always 2x: on a 1x display text snaps to whole points, on Retina to half points, so the
            // same board gave other frames with the lid shut on an external screen (2026-11-19).
            AnyView(view.frame(width: width, height: h, alignment: .top).background(Theme.canvas)
                .boardFrames(into: sink).environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.displayScale, 2))
        }
        var h: CGFloat
        switch height {
        case .fixed(let f): h = f
        case .content: h = 1400
        }
        let host = NSHostingView(rootView: root(h))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let win = RetinaWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: h), styleMask: .borderless,
                           backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.isExcludedFromWindowsMenu = true
        win.contentView = host
        defer { win.contentView = nil }
        func size(_ h: CGFloat) {
            host.frame = NSRect(x: 0, y: 0, width: width, height: h)
            win.setContentSize(NSSize(width: width, height: h))
        }
        size(h)
        var settled = await settle(host, sink, limit: limit)
        guard !Task.isCancelled else { return nil }
        var clipped = false
        if case .content(let bottom) = height {
            // A scroll view has no fitting height: the sections say how far they reach.
            let reach = (sink.frames.map { $0.y + $0.h }.max() ?? 40) + bottom
            clipped = reach > maxHeight
            let want = min(max(reach.rounded(.up), 40), maxHeight)
            if abs(want - h) > 0.5 {
                h = want
                host.rootView = root(h)
                size(h)
                settled = await settle(host, sink, limit: limit)
                guard !Task.isCancelled else { return nil }
            }
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return Picture(png: png, frames: sink.frames, offered: sink.offered, size: CGSize(width: width, height: h),
                       settled: settled, clipped: clipped, seconds: Date().timeIntervalSince(start), plans: sink.plans)
    }

    /// Waits until two turns in a row give the same frames. A fixed wait was 1.5 s a pass in the
    /// shot tests; most boards are still after two turns.
    private static func settle(_ host: NSView, _ sink: BoardShotSink, limit: Double) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        var last: [BoardFrame]? = nil
        var same = 0
        while !Task.isCancelled, Date() < end {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return false }
            host.layoutSubtreeIfNeeded()
            if sink.frames == last {
                same += 1
                if same >= 2 { return true }
            } else {
                same = 0
                last = sink.frames
            }
        }
        return false
    }
}

/// A window that draws at 2x on any display, so a board picture and its frames do not depend on
/// which screen is attached.
private final class RetinaWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}
