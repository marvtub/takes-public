import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Takes

@MainActor
struct BrollTests {
    @Test(arguments: [false, true]) func previewActionsFitWithoutWrapping(added: Bool) throws {
        let clip = BrollClip(url: FileManager.default.temporaryDirectory.appending(path: "Desk.mov"), folder: "Desk")
        let actions = BrollPlayer(clip: clip, added: added, add: {}, remove: {}, trash: {}, close: {}).actions
        let ideal = try #require(ImageRenderer(content: actions.fixedSize()).nsImage)
        #expect(ideal.size.width <= BrollPlayer.detailsWidth)

        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        for (name, scheme, _) in PolishShots.looks {
            let view = actions.frame(width: BrollPlayer.detailsWidth).padding().background(Theme.paper)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appending(path: "broll-\(added ? "remove" : "add")-\(name).png"))
        }
    }

    @Test func posterCacheIsBoundedByCountLimit() {
        BrollLib.clearPosterCache()
        defer { BrollLib.clearPosterCache() }

        let total = BrollLib.posterCacheLimit + 50
        let urls = (0..<total).map { URL(fileURLWithPath: "/tmp/broll-cache-test-\($0).mov") }
        for url in urls {
            BrollLib.storePoster(NSImage(size: NSSize(width: 16, height: 9)), for: url)
        }
        let retained = urls.filter { BrollLib.cachedPoster($0) != nil }.count
        #expect(retained > 0)
        #expect(retained <= BrollLib.posterCacheLimit)
    }
}
