import AppKit
import SwiftUI

/// Takes › Settings (⌘,): Appearance (mode, palette, accent, text size), Agents (which agent runs
/// the chat and on which model, and which agents can open the library: 2026-10-11), Gemini (what the key is
/// for, 2026-10-08), Usage (the opt-in counts, 2026-10-10), the archived sessions, which the sidebar no longer shows, and in the admin
/// build what is private and what is public (2026-10-07). Higgsfield, Voices and the plugins moved
/// to the Plugins board in the sidebar (2026-10-08).
struct SettingsView: View {
    var library: Library
    @AppStorage("settingsPage") private var page = SettingsPage.appearance.rawValue

    enum SettingsPage: String, CaseIterable, Identifiable {
        case appearance, agents, iphone, search, gemini, usage, archived, privacy
        var id: String { rawValue }
        var name: String {
            switch self {
            case .appearance: return "Appearance"
            case .agents: return "Agents"
            case .iphone: return "iPhone"
            case .search: return "Search"
            case .gemini: return "Gemini"
            case .usage: return "Usage"
            case .archived: return "Archived"
            // In Public view the tab is only the way back: it names the switch (2026-10-22).
            case .privacy: return PublicView.on ? "Public view" : "Private"
            }
        }
        var icon: String {
            switch self {
            case .appearance: return "paintpalette"
            case .agents: return "cpu"
            case .iphone: return "iphone"
            case .search: return "magnifyingglass"
            case .gemini: return "key"
            case .usage: return "chart.bar"
            case .archived: return "archivebox"
            case .privacy: return PublicView.on ? "eye" : "lock"
            }
        }
        /// Private shows only where there is a list (the admin build).
        static var shown: [SettingsPage] {
            allCases.filter {
                switch $0 {
                case .privacy: return !PrivatePlugins.features.isEmpty
                default: return true
                }
            }
        }
    }

    var body: some View {
        let current = SettingsPage(rawValue: page).flatMap { SettingsPage.shown.contains($0) ? $0 : nil } ?? .appearance
        HStack(spacing: 0) {
            // Mod sections (board settings, 2026-11-11): the page list and the open page; each page has a board of its own.
            BoardSections(board: "settings", available: Self.sectionIDs, snapshots: { Self.snapshots(current) }) { id in
                if id == "settings.nav" { nav(current) } else { pageView(current) }
            }
        }
        .frame(width: 760, height: 560)
    }

    nonisolated static let sectionIDs = ["settings.nav", "settings.page"]

    static func snapshots(_ current: SettingsPage) -> [String: [String: Any]] {
        ["settings.nav": ["title": "Settings", "page": current.rawValue,
                          "pages": SettingsPage.shown.map { ["id": $0.rawValue, "name": $0.name, "icon": $0.icon, "on": $0 == current] }],
         "settings.page": ["page": current.rawValue, "board": "settings.\(current.rawValue)"]]
    }

    /// The page list, with the line on its right.
    @ViewBuilder private func nav(_ current: SettingsPage) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings").font(Theme.display(17)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10).padding(.bottom, 12)
                ForEach(SettingsPage.shown) { p in
                    Button { withAnimation(Theme.motion) { page = p.rawValue } } label: {
                        // A fixed column for the icon: their widths differ, and the names started
                        // anywhere from 83 to 99 pt in (2026-11-07).
                        Label { Text(p.name) } icon: { Image(systemName: p.icon).frame(width: 18) }
                            .font(Theme.sans(13, p == current ? .semibold : .regular))
                            .foregroundStyle(p == current ? Theme.ink : Theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 8).fill(p == current ? Theme.hover : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.top, 20)
            .frame(width: 180)
            .background(Theme.surface)
            Rule(vertical: true)
    }

    private func pageView(_ current: SettingsPage) -> some View {
            Group {
                switch current {
                case .appearance: AppearancePage()
                case .agents: AgentsPage()
                case .iphone: PhonePage()
                case .search: SearchPage()
                case .gemini: GeminiPage()
                case .usage: UsagePage()
                case .archived: ArchivedPage(library: library)
                case .privacy: PrivatePage(features: PrivatePlugins.features)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
    }
}

/// The archived sessions: out of the sidebar, still on disk.
struct ArchivedPage: View {
    @Environment(AppModel.self) var app
    @Environment(\.openWindow) private var openWindow
    var library: Library

    var body: some View {
        let archived = library.projects.flatMap { p in
            (library.grouped[p.url] ?? []).filter(\.archived).map { (project: p.name, session: $0) }
        }
        VStack(alignment: .leading, spacing: 0) {
            BoardSections(board: "settings.archived", available: Self.sectionIDs(empty: archived.isEmpty), region: "page",
                          snapshots: { Self.snapshots(archived) }) { section($0, archived) }
        }
    }

    /// Mod sections (2026-11-11): heading, then the list or its empty line. The rows' buttons stay native.
    nonisolated static func sectionIDs(empty: Bool) -> [String] {
        ["settings.archived.heading", empty ? "settings.archived.empty" : "settings.archived.list"]
    }

    private static func snapshots(_ archived: [(project: String, session: SessionSummary)]) -> [String: [String: Any]] {
        ["settings.archived.heading": ["title": "Archived", "line": "Out of the sidebar, still on disk. Unarchive one to bring it back."],
         "settings.archived.empty": ["line": "Nothing archived."],
         "settings.archived.list": ["count": archived.count, "rows": archived.prefix(50).map {
             ["project": $0.project, "title": $0.session.title, "path": $0.session.url.path, "takes": $0.session.takeCount] as [String: Any] }]]
    }

    @ViewBuilder private func section(_ id: String, _ archived: [(project: String, session: SessionSummary)]) -> some View {
        switch id {
        case "settings.archived.heading":
            // The same large title as Appearance, Agents, Search and Gemini (2026-11-08).
            VStack(alignment: .leading, spacing: 6) {
                Text("Archived").font(Theme.display(26)).foregroundStyle(Theme.ink)
                Text("Out of the sidebar, still on disk. Unarchive one to bring it back.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 20)
        case "settings.archived.empty":
                Text("Nothing archived.").font(Theme.sans(12.5)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
        case "settings.archived.list":
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(archived, id: \.session.url) { item in
                            ArchivedRow(project: item.project, session: item.session, library: library) {
                                app.board = nil
                                library.select(item.session.url)
                                openWindow(id: "main")
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
        default: EmptyView()
        }
    }
}

private struct ArchivedRow: View {
    let project: String
    let session: SessionSummary
    var library: Library
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(project) · \(SessionList.when(session.createdAt)) · \(session.takeCount) take\(session.takeCount == 1 ? "" : "s")")
                    .font(Theme.sans(11.5)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { library.reveal(session.url) } label: {
                Image(systemName: "folder").font(.system(size: 12)).frame(width: 26, height: 26)
            }
            .buttonStyle(IconButtonStyle())
            .help("Show in Finder")
            Button("Unarchive") {
                library.setArchived([session.url], false)
                open()
            }
            .help("Back into the sidebar, and open it")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9).fill(hover ? Theme.hover : .clear))
        .onHover { hover = $0 }
    }
}

// MARK: - Private

/// What is private and what is public (2026-10-07), from Plugins/Private/FeatureMap.swift.
struct PrivatePage: View {
    let features: [FeatureEntry]
    @Environment(AppModel.self) var app
    @Bindable private var view = PublicView.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoardSections(board: "settings.privacy", available: Self.sectionIDs(publicView: view.isOn), region: "page",
                          snapshots: { snapshots }) { section($0) }
            Spacer(minLength: 0)
        }
    }

    /// Mod sections (2026-11-11). In Public view only the switch shows: the list names the admin parts (2026-10-22).
    nonisolated static func sectionIDs(publicView: Bool) -> [String] {
        ["settings.privacy.heading", "settings.privacy.public_view"] + (publicView ? [] : ["settings.privacy.features"])
    }

    private var snapshots: [String: [String: Any]] {
        ["settings.privacy.heading": ["title": "Private and public", "line": "This build has everything. The public copy on GitHub has only what is public."],
         "settings.privacy.public_view": ["on": view.isOn],
         "settings.privacy.features": ["count": features.count, "groups": FeatureEntry.Kind.allCases.map { kind in
             ["kind": kind.rawValue, "rows": features.filter { $0.kind == kind }.map {
                 ["name": $0.name, "icon": $0.icon, "what": $0.what, "code": $0.code] as [String: Any] }] as [String: Any] }]]
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "settings.privacy.heading":
            VStack(alignment: .leading, spacing: 6) {
                Text("Private and public").font(Theme.display(26)).foregroundStyle(Theme.ink)
                Text("This build has everything. The public copy on GitHub has only what is public.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 20)
        case "settings.privacy.public_view":
            publicViewRow  // its line is the board's (BoardChromeTable)
        case "settings.privacy.features": list
        default: EmptyView()
        }
    }

    /// Public view (2026-10-22): see Takes as a user of the public copy sees it.
    private var publicViewRow: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Public view").font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink)
                Text("Hide the admin parts and use Takes as the public app. Your data and jobs stay. Chats change at their next message.")
                    .font(Theme.sans(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            TakesSwitch(selection: PublicView.binding(app), options: [(false, "Off"), (true, "On")])
        }
        .padding(.horizontal, 32).padding(.vertical, 14)
    }

    private var list: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(FeatureEntry.Kind.allCases, id: \.self) { kind in
                        let rows = features.filter { $0.kind == kind }
                        if !rows.isEmpty { group(kind, rows) }
                    }
                }
                .padding(.horizontal, 32).padding(.vertical, 20)
            }
    }

    private func group(_ kind: FeatureEntry.Kind, _ rows: [FeatureEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(kind == .shipped ? Theme.live : kind == .ownFiles ? Theme.faint : Theme.accent).frame(width: 6, height: 6)
                Text(kind.rawValue.uppercased()).font(Theme.sans(10.5, .semibold)).tracking(0.6).foregroundStyle(Theme.muted)
                Text("\(rows.count)").font(Theme.mono(10.5)).foregroundStyle(Theme.faint)
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, f in
                    if i > 0 { Rule().opacity(0.6) }
                    row(f)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
        }
    }

    private func row(_ f: FeatureEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: f.icon).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink)
                Text(f.what).font(Theme.sans(11.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if !f.code.isEmpty {
                // One path a line, its folders cut from the front: "ios/TakesPhone/Private/" broke away
                // from its file name (2026-11-07). The hover has the whole path.
                VStack(alignment: .trailing, spacing: 1) {
                    ForEach(f.code.filter { !$0.hasPrefix("plugin ") }, id: \.self) { path in
                        Text(path).lineLimit(1).truncationMode(.head).help(path)
                    }
                }
                .font(Theme.mono(10.5)).foregroundStyle(Theme.faint).frame(maxWidth: 240, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

// MARK: - Appearance

/// Mode, palette, accent and text size, each with a small preview (2026-10-04, after Codex's page).
struct AppearancePage: View {
    @Environment(\.colorScheme) private var scheme
    private var look: Look { Look.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BoardSections(board: "settings.appearance", available: Self.sectionIDs, snapshots: { snapshots }) { section($0) }
            }
            .padding(.horizontal, 32).padding(.vertical, 28)
            .animation(Theme.motion, value: look.palette)
            .animation(Theme.motion, value: look.accent)
            .animation(Theme.motion, value: look.mode)
        }
    }

    /// Mod sections (2026-11-11): the heading is a mod's to redraw; the pickers stay native.
    nonisolated static let sectionIDs = ["settings.appearance.heading", "settings.appearance.mode", "settings.appearance.theme",
                                         "settings.appearance.accent", "settings.appearance.text_size", "settings.appearance.reset"]

    private var snapshots: [String: [String: Any]] {
        ["settings.appearance.heading": ["title": "Appearance"],
         "settings.appearance.mode": ["mode": look.mode.rawValue, "modes": Look.Mode.allCases.map { ["id": $0.rawValue, "name": $0.name] }],
         "settings.appearance.theme": ["palette": look.palette.rawValue, "palettes": ThemePalette.allCases.map { ["id": $0.rawValue, "name": $0.name, "blurb": $0.blurb] }],
         "settings.appearance.accent": ["accent": look.accent?.rawValue ?? NSNull(), "name": look.accent?.name ?? "From the theme",
                                        "accents": ThemeAccent.allCases.map { ["id": $0.rawValue, "name": $0.name] }],
         "settings.appearance.text_size": ["step": TextSize.shared.step, "name": TextSize.shared.name, "keys": "⌘+ ⌘−"],
         "settings.appearance.reset": ["is_default": look.isDefault]]
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "settings.appearance.heading":
                Text("Appearance").font(Theme.display(26)).foregroundStyle(Theme.ink)
        case "settings.appearance.mode":
                group("Mode") {
                    HStack(spacing: 14) {
                        ForEach(Look.Mode.allCases) { m in
                            tile(selected: look.mode == m, name: m.name) {
                                switch m {
                                case .light: MiniWindow(spec: look.colors.spec, dark: false)
                                case .dark: MiniWindow(spec: look.colors.spec, dark: true)
                                case .system:
                                    ZStack {
                                        MiniWindow(spec: look.colors.spec, dark: false)
                                        MiniWindow(spec: look.colors.spec, dark: true)
                                            .mask(HalfMask())
                                    }
                                }
                            } action: { look.mode = m }
                        }
                    }
                }
        case "settings.appearance.theme":
                group("Theme") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 16) {
                        ForEach(ThemePalette.allCases) { p in
                            tile(selected: look.palette == p, name: p.name, blurb: p.blurb) {
                                MiniWindow(spec: ThemeColors(p.spec, accent: look.accent).spec, dark: scheme == .dark)
                            } action: { look.palette = p }
                        }
                    }
                }
        case "settings.appearance.accent":
                group("Accent") {
                    HStack(spacing: 12) {
                        swatch(nil)
                        ForEach(ThemeAccent.allCases) { swatch($0) }
                        Spacer(minLength: 0)
                        Text(look.accent?.name ?? "From the theme")
                            .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                            .contentTransition(.opacity)
                    }
                }
        case "settings.appearance.text_size":
                group("Text size") {
                    TakesSwitch(selection: Binding(get: { TextSize.shared.step }, set: { TextSize.shared.step = $0 }),
                                options: TextSize.factors.indices.map { ($0, ["Normal", "Large", "Larger"][$0]) }, fill: true)
                        .frame(width: 260)
                    .help("Also ⌘+ and ⌘−")
                }
        case "settings.appearance.reset":
                HStack {
                    Spacer()
                    Button("Reset to default") { withAnimation(Theme.motion) { look.reset() } }
                        .buttonStyle(BracketButtonStyle())
                        .disabled(look.isDefault)
                }
        default: EmptyView()
        }
    }

    private func group(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 18)
    }

    /// A preview with a name under it; the picked one gets an accent ring.
    private func tile(selected: Bool, name: String, blurb: String? = nil,
                      @ViewBuilder preview: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                preview()
                    .frame(height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(name).font(Theme.sans(12.5, .semibold)).foregroundStyle(Theme.ink)
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.accent)
                        }
                    }
                    if let blurb { Text(blurb).font(Theme.sans(11.5)).foregroundStyle(Theme.faint).lineLimit(1) }
                }
                .padding(.horizontal, 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .frame(maxWidth: 170)
    }

    private func swatch(_ a: ThemeAccent?) -> some View {
        let pair = a?.accent ?? look.palette.spec.accent
        let on = look.accent == a
        return Button { look.accent = a } label: {
            Circle().fill(Color(nsColor: ThemeColors.ns(pair)))
                .frame(width: 22, height: 22)
                .overlay {
                    if a == nil { Text("A").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
                }
                .padding(3)
                .overlay(Circle().strokeBorder(on ? Theme.ink.opacity(0.7) : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .help(a?.name ?? "The theme's own accent")
    }
}

/// The right half, slanted: the System tile shows light and dark side by side.
private struct HalfMask: View {
    var body: some View {
        GeometryReader { g in
            Path { p in
                p.move(to: CGPoint(x: g.size.width * 0.58, y: 0))
                p.addLine(to: CGPoint(x: g.size.width, y: 0))
                p.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                p.addLine(to: CGPoint(x: g.size.width * 0.42, y: g.size.height))
                p.closeSubpath()
            }
        }
    }
}

/// A tiny Takes window in one palette: sidebar, a card with lines, the accent button.
struct MiniWindow: View {
    let spec: PaletteSpec
    let dark: Bool

    private func c(_ p: Pair) -> Color { Color(nsColor: NSColor(hex: p.value(dark: dark))) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) {
                        Circle().fill(Color(nsColor: NSColor(hex: $0))).frame(width: 4, height: 4)
                    }
                }
                .padding(.bottom, 4)
                RoundedRectangle(cornerRadius: 2).fill(c(spec.ink).opacity(0.10)).frame(height: 7)
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(c(spec.muted).opacity(0.55)).frame(width: [26, 20, 23][i], height: 3)
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(width: 44)
            .frame(maxHeight: .infinity)
            .background(c(spec.surface))
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(c(spec.ink)).frame(width: 40, height: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(c(spec.muted).opacity(0.7)).frame(width: 56, height: 3)
                    Capsule().fill(c(spec.faint).opacity(0.7)).frame(width: 44, height: 3)
                    HStack(spacing: 4) {
                        Capsule().fill(c(spec.accent)).frame(width: 22, height: 7)
                        Capsule().fill(c(spec.accentSoft)).frame(width: 16, height: 7)
                    }
                    .padding(.top, 2)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).fill(c(spec.paper)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(c(spec.border)))
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(c(spec.canvas))
        }
    }
}
