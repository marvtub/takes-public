import AppKit
import CoreText
import SwiftUI
import Testing
@testable import Takes

@MainActor
struct MenuKitTests {
    private func items() -> [MenuItem] {
        @MenuBuilder func build() -> [MenuItem] {
            MenuButton("Open", icon: "play") {}
            MenuGroup("Move to project", icon: "folder") {
                MenuButton("Inbox") {}
                MenuButton("Takes Launch", checked: true) {}
            }
            MenuButton("Disabled", enabled: false) {}
            MenuDivider()
            MenuDivider()
            MenuButton("Move to Trash", icon: "trash", danger: true) {}
            MenuDivider()
        }
        return build()
    }

    /// Dividers never start, end or double; a closed group hides its rows.
    @Test func visibleRows() {
        let st = MenuState()
        let rows = st.visible(items()).map(\.item.title)
        #expect(rows == ["Open", "Move to project", "Disabled", "", "Move to Trash"])
        st.open.insert("g:Move to project")
        #expect(st.visible(items()).count == 7)
    }

    /// Arrow keys skip disabled rows and wrap; → opens a group, ← closes it from a child.
    @Test func keys() {
        let st = MenuState()
        let list = items()
        st.move(1, in: list)
        #expect(st.highlight == "b:Open")
        st.move(1, in: list)
        #expect(st.highlight == "g:Move to project")
        st.side(true, in: list)
        #expect(st.open.contains("g:Move to project"))
        st.move(1, in: list)
        #expect(st.highlight == "g:Move to project/b:Inbox")
        st.side(false, in: list)
        #expect(st.open.isEmpty && st.highlight == "g:Move to project")
        st.move(-1, in: list)
        st.move(-1, in: list)
        #expect(st.highlight == "b:Move to Trash")
        st.jump("o", in: list)
        #expect(st.highlight == "b:Open")
    }

    /// Typing finds rows in closed groups too.
    @Test func find() {
        let st = MenuState()
        st.query = "inb"
        #expect(st.visible(items()).map(\.item.title) == ["Move to project", "Inbox"])
    }

    /// The kit in light and dark, to look at: `TAKES_SNAPSHOT=/dir ./test.sh --filter MenuKit`.
    @Test func sheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets")
        for f in (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSAppearance.current = NSAppearance(named: appearance)
            let st = MenuState()
            st.open.insert("g:Move to project")
            st.highlight = "g:Move to project/b:Inbox"
            let logo = MenuState()
            logo.highlight = "b:Settings…"
            let long = MenuState()
            long.searchable = true
            long.query = "ber"
            @State var mode = "Newest"
            let v = HStack(alignment: .top, spacing: 28) {
                TakesMenuList(content: items, state: st)
                TakesMenuList(content: {
                    @MenuBuilder func b() -> [MenuItem] {
                        MenuButton("Settings…", icon: "gearshape", detail: "⌘ ,") {}
                        MenuDivider()
                        MenuLabel("Appearance")
                        MenuView("look") { LookPicker() }
                        MenuDivider()
                        MenuButton("Reveal library in Finder", icon: "folder") {}
                        MenuButton("About Takes", icon: "info.circle") {}
                    }
                    return b()
                }, state: logo, width: 264)
                TakesMenuList(content: {
                    ["Berlin", "Bern", "Bermuda", "New York", "Pacific Time", "Tokyo", "London", "Paris", "Sydney"]
                        .map { MenuButton($0, detail: "5:02 PM", checked: $0 == "Berlin") {}.item }
                }, state: long)
                VStack(alignment: .leading, spacing: 20) {
                    TakesSwitch(selection: .constant("Newest"), options: [("Newest", "Newest"), ("Most reach", "Most reach"), ("Best rate", "Best rate")])
                    TakesConfirm(title: "New project", message: "A folder for a set of videos.", confirm: "Create",
                                 field: .constant("Launch"), onConfirm: {}, onCancel: {})
                        .menuChrome()
                }
            }
            .padding(30).background(Theme.canvas)
            .environment(\.colorScheme, name == "dark" ? .dark : .light)
            let r = ImageRenderer(content: v)
            r.scale = 2
            let cg = try #require(r.cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appending(path: "menukit-\(name).png"))
        }
    }

    /// A layer kept under another one (Record under Assets) must not take the right-click: its
    /// smaller menu region won, and the asset tile on top had no menu (2026-10-13).
    @Test func aHiddenLayerTakesNoRightClick() async {
        @MenuBuilder func top() -> [MenuItem] { MenuButton("Move to Trash", icon: "trash", danger: true) {} }
        @MenuBuilder func under() -> [MenuItem] { MenuButton("Take row") {} }
        func view(hidden: Bool) -> some View {
            ZStack {
                Color.clear.frame(width: 40, height: 40).takesContextMenu { under() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).liveLayer(!hidden)
                Color.clear.frame(width: 200, height: 200).takesContextMenu { top() }
            }
            .frame(width: 300, height: 300)
        }
        for hidden in [false, true] {
            let h = NSHostingView(rootView: AnyView(view(hidden: hidden)))
            h.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
            let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 300, height: 300), styleMask: [.borderless],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = h
            w.orderFrontRegardless()
            h.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
            let e = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 150, y: 150), modifierFlags: [],
                                       timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1)!
            let title = ContextMenus.shared.region(for: e)?.content?().first?.title
            #expect(title == (hidden ? "Move to Trash" : "Take row"))
            w.orderOut(nil)
        }
    }

    /// The chat floats over the asset list: its own rows answer, and where it has none, nothing
    /// does. A right-click on a video in the chat revealed a sound under it (2026-12-22).
    @Test func aFloatingLayerHidesTheMenusUnderIt() async {
        @MenuBuilder func under() -> [MenuItem] { MenuButton("Sound tile") {} }
        @MenuBuilder func card() -> [MenuItem] { MenuButton("Chat video") {} }
        func view(on: Bool) -> some View {
            ZStack {
                // Smaller than the card, so the smallest region alone would pick it.
                HStack(spacing: 0) {
                    Color.clear.frame(width: 40, height: 40).takesContextMenu { under() }.frame(width: 150)
                    Color.clear.frame(width: 40, height: 40).takesContextMenu { under() }.frame(width: 150)
                }
                HStack(spacing: 0) {
                    Color.clear.frame(width: 100, height: 100).takesContextMenu { card() }.frame(width: 150)
                    Color.clear.frame(width: 150)
                }
                .frame(width: 300, height: 300)
                .menuLayer()
                .liveLayer(on)
            }
            .frame(width: 300, height: 300)
        }
        for on in [true, false] {
            let h = NSHostingView(rootView: AnyView(view(on: on)))
            h.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
            let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 300, height: 300), styleMask: [.borderless],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = h
            w.orderFrontRegardless()
            h.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
            func title(x: CGFloat) -> String? {
                let e = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: x, y: 150), modifierFlags: [],
                                           timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
                return ContextMenus.shared.region(for: e)?.content?().first?.title
            }
            #expect(title(x: 75) == (on ? "Chat video" : "Sound tile"))
            #expect(title(x: 225) == (on ? nil : "Sound tile"))
            w.orderOut(nil)
        }
    }

    /// A video in a reply has its own menu, with the file rows in the one order (2026-12-22).
    @Test func aVideoInTheChatHasItsOwnMenu() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "takes-cardmenu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = root.appending(path: "Alpha/2026-12-22-one")
        try FileManager.default.createDirectory(at: session.appending(path: "edits"), withIntermediateDirectories: true)
        let doc = SessionDoc(url: session)
        doc.meta = SessionMeta(title: "One", createdAt: Date(), named: true)
        doc.save()
        let video = session.appending(path: "edits/brain-scan-v2.mp4")
        try Data().write(to: video)
        let app = AppModel()
        app.library.setRoot(root)
        @MenuBuilder func under() -> [MenuItem] { MenuButton("Sound tile") {} }
        let h = NSHostingView(rootView: AnyView(ZStack {
            Color.clear.frame(width: 40, height: 40).takesContextMenu { under() }
            FileRefCard(url: video).frame(width: 280).menuLayer()
        }.frame(width: 300, height: 300).environment(app)))
        h.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 300, height: 300), styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = h
        w.orderFrontRegardless()
        defer { w.orderOut(nil) }
        h.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(100))
        let e = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 150, y: 150), modifierFlags: [],
                                   timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                   eventNumber: 0, clickCount: 1, pressure: 1)!
        let rows = ContextMenus.shared.region(for: e)?.content?() ?? []
        // The voice rows depend on the Voices plugin of this Mac.
        let voice = ["Fix Words\u{2026}", "Change Voice\u{2026}"]
        #expect(rows.map(\.title).filter { !voice.contains($0) } == ["Open in Takes", "Open", "Reveal in Finder", "Copy Path"])
    }
}
