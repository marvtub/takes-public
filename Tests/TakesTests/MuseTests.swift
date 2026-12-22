import AppKit
import SwiftUI
import Testing
@testable import Takes

@MainActor struct MuseTests {
    @Test func editsConfirmMuseBillingWithoutChangingOtherDefaults() {
        let file = "generated/coast-v1.png"
        let draft = Higgsfield.imageDraft(file, model: "Muse Image 2")
        #expect(draft.contains("muse action=image"))
        #expect(draft.contains("confirm billing"))
        #expect(!draft.contains("make_image"))
        #expect(Higgsfield.imageDraft(file, model: "GPT Image") == Higgsfield.imageDraft(file))
    }

    @Test func failedMuseJobNeverAsksChatToResubmit() throws {
        let data = Data(#"{"id":"muse-12345678","tool":"muse","status":"error","error":"offline"}"#.utf8)
        let job = try #require(Job.decode(data, folder: FileManager.default.temporaryDirectory, generate: true))
        let note = JobBoard.note(for: [job])
        #expect(note.contains("get_job"))
        #expect(!note.contains("run it again"))
        #expect(note.contains("Do not resubmit"))
    }

    @Test func publicPlugin() throws {
        let plugin = try #require(Plugins.built.first { $0.id == "muse" })
        #expect(plugin.settings != nil)
        #expect(PluginsCarousel.kind(plugin.id, hasBoard: false) == "Images and video")
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            // SecureField and links need AppKit. Draw the content without the account check.
            let view = MusePage().content.frame(width: 520).padding().background(Theme.canvas).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            win.contentView = host
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appending(path: "muse-\(name).png"))
        }
    }
}
