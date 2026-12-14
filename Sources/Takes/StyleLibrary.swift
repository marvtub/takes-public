import AppKit
import AVFoundation
import CoreText
import SwiftUI
import UniformTypeIdentifiers

// The style library: a style guide, design tokens and reusable assets, for Claude to build on and for
// you to review and comment on.
//
//   <root>/_library/styles/<Style>/     your named styles (Magazine, …); each project picks one
//   <root>/<project>/_library/          one project's own additions (win over the style)
//   <root>/<project>/_library/project.json   {"style": "<Style>"}: the project's pick
//
// Each style and each project library has the layout of a claude.ai Design System, so it exports cleanly:
//
//   README.md                          the style guide
//   tokens.json                        colours, type, spacing, radius as lists of {name, value, usage}
//   assets/<Group>/<name>-vN.<ext>     logos, icons, images, motion graphics (rendered .mp4)
//   fonts/                             font files
//   src/                               sources, e.g. HyperFrames compositions (not shown)
//   comments.json, comments/           your comments, same format as a session's
//   style.json                         (styles only) {"template", "description", "source", "status": "new"}
//   preview.mp4, preview.png           (styles only) the shared sample clip in this style
//   assets.json                        each asset's note and the session it came from (library action=save)
//
// A video can pick its own style (session.json "style"); else it uses its project's.
//
// Folders whose name starts with "_" are never projects or sessions.

enum StyleLib {
    static let folder = "_library"

    static func user(root: URL) -> URL { root.appending(path: folder) }
    static func project(_ project: URL) -> URL { project.appending(path: folder) }
    static func styles(root: URL) -> URL { user(root: root).appending(path: "styles") }
    static func style(_ name: String, root: URL) -> URL { styles(root: root).appending(path: name) }

    /// Your styles, A–Z.
    static func styleNames(root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(at: styles(root: root), includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles])) ?? [])
            .filter(\.hasDirectoryPath).map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The style a project uses: its pick, else Magazine, else the first one.
    static func chosen(project: URL, root: URL) -> String? {
        let names = styleNames(root: root)
        let file = self.project(project).appending(path: "project.json")
        if let data = try? Data(contentsOf: file),
           let pick = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["style"] as? String,
           names.contains(pick) { return pick }
        return names.contains("Magazine") ? "Magazine" : names.first
    }

    /// The style a video uses: its own pick, else its project's.
    static func chosen(session: URL, pick: String?, root: URL) -> String? {
        if let pick, styleNames(root: root).contains(pick) { return pick }
        return chosen(project: session.deletingLastPathComponent(), root: root)
    }

    /// Every style with what the Styles gallery shows. Walks the sessions: call it off the main thread.
    static func cards(root: URL) -> [StyleCard] {
        let fm = FileManager.default
        let names = styleNames(root: root)
        var used: [String: [URL]] = [:]
        let projects = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix("_") }
        for p in projects {
            let projectStyle = chosen(project: p, root: root)
            for s in (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            where s.hasDirectoryPath && !s.lastPathComponent.hasPrefix("_") {
                let edits = (try? fm.contentsOfDirectory(atPath: s.appending(path: "edits").path)) ?? []
                guard edits.contains(where: { ["mp4", "mov"].contains(($0 as NSString).pathExtension.lowercased()) }) else { continue }
                let pick = json(s.appending(path: "session.json"))["style"] as? String
                if let name = pick.flatMap({ names.contains($0) ? $0 : nil }) ?? projectStyle {
                    used[name, default: []].append(s)
                }
            }
        }
        return names.map { n in
            let dir = style(n, root: root)
            let meta = json(dir.appending(path: "style.json"))
            let file = { (name: String) -> URL? in
                let u = dir.appending(path: name)
                return fm.fileExists(atPath: u.path) ? u : nil
            }
            return StyleCard(name: n, description: meta["description"] as? String ?? "",
                             source: meta["source"] as? String, isNew: meta["status"] as? String == "new",
                             video: file("preview.mp4"), poster: file("preview.png"), usedBy: (used[n] ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent })
        }
    }

    static func json(_ url: URL) -> [String: Any] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    /// The styles Takes ships, in the app's Resources/styles (2026-10-08: a new user saw an empty
    /// Styles board). Each is copied into the library once. A style of the same name that is already
    /// there stays as it is, and one you delete does not come back: "seededStyles" remembers, per
    /// library folder. Returns the names it copied.
    static let seededKey = "seededStyles"

    @discardableResult
    static func seed(from shipped: URL, root: URL, defaults: UserDefaults = .standard) -> [String] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(at: shipped, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter(\.hasDirectoryPath).map(\.lastPathComponent).sorted()
        guard !names.isEmpty else { return [] }
        let key = root.standardizedFileURL.path
        var all = defaults.dictionary(forKey: seededKey) as? [String: [String]] ?? [:]
        var done = Set(all[key] ?? [])
        var copied: [String] = []
        try? fm.createDirectory(at: styles(root: root), withIntermediateDirectories: true)
        for n in names where !done.contains(n) {
            let dest = style(n, root: root)
            if !fm.fileExists(atPath: dest.path), (try? fm.copyItem(at: shipped.appending(path: n), to: dest)) != nil {
                copied.append(n)
            }
            done.insert(n)
        }
        all[key] = done.sorted()
        defaults.set(all, forKey: seededKey)
        return copied
    }

    /// He keeps a new style: it loses its "New" mark.
    static func keep(_ name: String, root: URL) {
        let url = style(name, root: root).appending(path: "style.json")
        var meta = json(url)
        meta["status"] = nil
        if let d = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: url, options: .atomic)
        }
    }

    static func choose(_ name: String, project: URL) {
        let dir = self.project(project)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["style": name], options: [.prettyPrinted]) {
            try? data.write(to: dir.appending(path: "project.json"), options: .atomic)
        }
    }

    /// The library folder a file sits in, if any: a style folder, or a project's _library.
    static func root(containing url: URL) -> URL? {
        let parts = url.standardizedFileURL.pathComponents
        guard let i = parts.lastIndex(of: folder) else { return nil }
        let end = parts.count > i + 3 && parts[i + 1] == "styles" ? i + 2 : i
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...end])))
    }

    /// The folder that holds the _library a file sits in: a project, or the Takes root for a style.
    static func owner(containing url: URL) -> URL? {
        let parts = url.standardizedFileURL.pathComponents
        guard let i = parts.lastIndex(of: folder), i > 0 else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<i])))
    }

    /// "logo-v3.svg" -> ("logo", 3). No -vN -> version nil.
    static func split(_ name: String) -> (base: String, version: Int?) {
        let url = URL(fileURLWithPath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        guard let r = stem.range(of: #"-v(\d+)$"#, options: .regularExpression),
              let n = Int(stem[r].dropFirst(2)) else { return (stem + ext, nil) }
        return (String(stem[..<r.lowerBound]) + ext, n)
    }
}

/// A style as the gallery shows it.
struct StyleCard: Identifiable, Hashable {
    let name: String
    let description: String
    let source: String?
    let isNew: Bool
    let video: URL?
    /// preview.png: the best frame. The video's first frame is often a blank title card.
    let poster: URL?
    /// What a click opens: preview.mp4, else preview.png.
    var preview: URL? { video ?? poster }
    /// Sessions with edits that use this style.
    let usedBy: [URL]
    var id: String { name }
}

/// One asset with all its versions, oldest first.
struct LibItem: Identifiable, Hashable {
    let group: String
    let name: String        // "logo.svg", without the version
    var versions: [Asset]
    var id: String { "\(group)/\(name)" }
    var latest: Asset { versions[versions.count - 1] }
}

struct AssetNote: Hashable {
    let note: String
    let from: String?
}

struct Swatch: Hashable {
    let name: String
    let value: String
    let usage: String
    let color: Color?
}

struct TypeSample: Hashable {
    let name: String
    let family: String      // first family in the stack
    let size: CGFloat
    let weight: Int
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var exists = false
    @Published private(set) var readme: String?
    @Published private(set) var swatches: [Swatch] = []
    @Published private(set) var type: [TypeSample] = []
    @Published private(set) var others: [(family: String, count: Int)] = []
    @Published private(set) var groups: [(name: String, items: [LibItem])] = []
    @Published private(set) var hasTokens = false
    /// assets.json: path in the library -> what it is, and the session it came from.
    @Published private(set) var notes: [String: AssetNote] = [:]
    var hasContent: Bool { exists && (readme != nil || hasTokens || !groups.isEmpty) }
    private(set) var url: URL?
    private var stamp: String = ""
    private static var registered: Set<String> = []

    func scan(_ dir: URL) {
        url = dir
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            if exists || url != dir { reset() }
            return
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var files: [Asset] = []
        if let walk = fm.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            let base = dir.standardizedFileURL.pathComponents.count
            for case let file as URL in walk {
                let parts = Array(file.standardizedFileURL.pathComponents.dropFirst(base))
                if parts.count == 1 && ["comments", "src"].contains(parts[0]) { walk.skipDescendants(); continue }
                guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                files.append(Asset(url: file, group: parts.first ?? "", name: parts.dropFirst().joined(separator: "/"),
                                   size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? .distantPast))
                if files.count >= 2000 { break }
            }
        }
        // Rebuild only when something changed on disk.
        let fresh = files.map { "\($0.url.path)|\($0.modified.timeIntervalSince1970)" }.sorted().joined(separator: "\n")
        guard fresh != stamp || !exists else { return }
        stamp = fresh
        exists = true

        let readmeURL = dir.appending(path: "README.md")
        readme = try? String(contentsOf: readmeURL, encoding: .utf8)
        registerFonts(files.filter { $0.group == "fonts" })
        readTokens(dir.appending(path: "tokens.json"))
        notes = StyleLib.json(dir.appending(path: "assets.json")).compactMapValues { v in
            guard let m = v as? [String: Any] else { return nil }
            return AssetNote(note: m["note"] as? String ?? "", from: m["from"] as? String)
        }

        var byItem: [String: LibItem] = [:]
        for f in files where f.group == "assets" {
            let parts = f.name.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let group = parts[0]
            let (base, _) = StyleLib.split(parts[1])
            let a = Asset(url: f.url, group: group, name: parts[1], size: f.size, modified: f.modified)
            byItem["\(group)/\(base)", default: LibItem(group: group, name: base, versions: [])].versions.append(a)
        }
        let items = byItem.values.map { item -> LibItem in
            var i = item
            i.versions.sort { (StyleLib.split($0.name).version ?? 0, $0.modified) < (StyleLib.split($1.name).version ?? 0, $1.modified) }
            return i
        }
        let grouped = Dictionary(grouping: items, by: \.group)
        groups = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { g in (g, grouped[g]!.sorted { $0.latest.modified > $1.latest.modified }) }
    }

    private func reset() {
        exists = false; readme = nil; swatches = []; type = []; others = []; groups = []; hasTokens = false; stamp = ""
        notes = [:]
    }

    private func registerFonts(_ fonts: [Asset]) {
        for f in fonts where ["otf", "ttf", "woff", "woff2"].contains(f.url.pathExtension.lowercased()) {
            guard !Self.registered.contains(f.url.path) else { continue }
            Self.registered.insert(f.url.path)
            CTFontManagerRegisterFontsForURL(f.url as CFURL, .process, nil)
        }
    }

    /// Reads the list shape a claude.ai Design System uses. Unknown values are shown as text.
    private func readTokens(_ file: URL) {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            hasTokens = false; swatches = []; type = []; others = []; return
        }
        hasTokens = true
        let color = json["color"] as? [String: Any]
        swatches = (color?["tokens"] as? [[String: Any]] ?? []).compactMap { t in
            guard let name = t["name"] as? String else { return nil }
            let raw: String
            if let s = t["value"] as? String { raw = s }
            else if let m = t["value"] as? [String: Any] {
                let first = ((color?["themes"] as? [[String: Any]])?.first?["id"] as? String) ?? "light"
                raw = (m[first] as? String) ?? (m.values.first as? String) ?? ""
            } else { raw = "" }
            return Swatch(name: name, value: raw, usage: t["usage"] as? String ?? "", color: Self.color(raw))
        }
        var samples: [TypeSample] = []
        if let t = json["type"] as? [String: Any] {
            let families = t["families"] as? [String: String] ?? [:]
            for g in t["groups"] as? [[String: Any]] ?? [] {
                let stack = families[g["family"] as? String ?? ""] ?? (g["family"] as? String ?? "")
                let family = stack.split(separator: ",").first.map {
                    $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                } ?? ""
                for s in g["styles"] as? [[String: Any]] ?? [] {
                    let size = Double(String(describing: s["fontSize"] ?? "16").replacingOccurrences(of: "px", with: "")) ?? 16
                    let weight = (s["fontWeight"] as? Int) ?? Int(String(describing: s["fontWeight"] ?? "400")) ?? 400
                    samples.append(TypeSample(name: s["name"] as? String ?? "", family: family, size: size, weight: weight))
                }
            }
        }
        type = samples
        others = json.keys.filter { !["color", "type", "name", "version", "meta"].contains($0) }.sorted().map { k in
            (k, ((json[k] as? [String: Any])?["tokens"] as? [Any])?.count ?? 0)
        }
    }

    /// #rgb, #rrggbb, #rrggbbaa. Anything else: nil (shown as text).
    static func color(_ s: String) -> Color? {
        var h = s.trimmingCharacters(in: .whitespaces)
        guard h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        let (r, g, b, a) = h.count == 6
            ? ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF, UInt64(255))
            : ((v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
        return Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }
}

// MARK: - Pane

/// The Styles board: fills the window like Performance. Every style side by side, then the open
/// style's guide, tokens and parts (with Claude's notes). A picked file plays on the left, where
/// you comment on it. Styles belong to no one video: a video picks its style on its Assets tab.
struct StylesBoard: View {
    @Environment(AppModel.self) var app
    let root: URL
    @StateObject private var store = LibraryStore()
    @StateObject private var comments = CommentStore()
    @State private var names: [String] = []
    @State private var cards: [StyleCard] = []
    /// The library whose parts show below the gallery: a style, or one project's own additions.
    @State private var opened: URL?
    @State private var projects: [URL] = []
    @State private var asking = false
    @State private var example = ""
    /// Styles or Effects (2026-10-28): the board's two pages, switched under its title.
    @AppStorage("stylesPage") private var page = "styles"
    @State private var askingEffect = false
    @State private var effectCount = 0
    @Namespace private var pageNS
    /// Videos and images for the next style, dropped on the board or in the sheet.
    @State private var dropped: [URL] = []
    /// When "Make it" was clicked (seconds since 1970), 0 when no style is being made. Kept so the
    /// Making card comes back when you leave the board and return.
    @AppStorage("styleMakingSince") private var makingSince: Double = 0
    /// The style being made, checked on file changes, chat changes and every few seconds.
    @State private var making: Making?
    /// When the Styles chat last went idle while a style was being made.
    @State private var idleSince: Date?

    private var openDir: URL? { opened ?? names.first.map { StyleLib.style($0, root: root) } }
    private var openName: String? { openDir.map { dir in
        dir.lastPathComponent == StyleLib.folder ? "only \(dir.deletingLastPathComponent().lastPathComponent)" : dir.lastPathComponent } }

    var body: some View {
        let ids = Self.sectionIDs(file: app.styleFile != nil, effects: page == "effects", library: openDir != nil && openName != nil,
                                  projects: !projects.isEmpty)
        HStack(spacing: 0) {
            BoardSections(board: "styles", available: ids.side, snapshots: { snapshots }) { section($0) }
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    VStack(alignment: .leading, spacing: 18) {
                        BoardSections(board: "styles", available: ids.head, snapshots: { snapshots }) { section($0) }
                    }
                    BoardSections(board: "styles", available: ids.page, snapshots: { snapshots }) { section($0) }
                }
                .padding(.horizontal, app.styleFile == nil ? 32 : 20).padding(.vertical, app.styleFile == nil ? 28 : 20)
                .frame(maxWidth: app.styleFile == nil ? 1100 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: app.styleFile == nil ? nil : 440)
            .frame(maxWidth: app.styleFile == nil ? .infinity : 440)
        }
        .background(Theme.paper)
        .onAppear { focus(); scan() }
        .onChange(of: app.styleFile) { focus(showPage: true) }
        .onChange(of: opened) { scan() }
        .onFilesChanged(in: StyleLib.user(root: root)) { if !app.isRecording { scan() } }
        .onExitCommand { app.styleFile = nil }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            NewStyleSheet.urls(from: providers) { url in
                if dropped.count < NewStyleSheet.most, !dropped.contains(url) { dropped.append(url) }
            }
            page = "styles"
            asking = true
            return true
        }
        .onChange(of: app.chats.styles.running) { checkMaking(); scan() }
        // A chat that fails at once changes nothing on disk: look again every few seconds.
        .task(id: makingSince) {
            while makingSince > 0 && !Task.isCancelled {
                checkMaking()
                try? await Task.sleep(for: .seconds(4))
            }
            checkMaking()
        }
    }

    // MARK: Mod sections (2026-11-11)

    /// The sections on screen, in order: the open file's stage on the left (side), the heading and
    /// the Styles · Effects switch (head), then the page under them.
    nonisolated static func sectionIDs(file: Bool, effects: Bool, library: Bool, projects: Bool) -> (side: [String], head: [String], page: [String]) {
        let page = effects ? ["styles.effects"]
            : ["styles.gallery"] + (library ? ["styles.library"] : []) + (projects ? ["styles.projects"] : [])
        return (file ? ["styles.stage"] : [], ["styles.header", "styles.pages"], page)
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "styles.stage":
            if let f = app.styleFile {
                stage(f).frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Theme.border).frame(width: 1)
            }
        case "styles.header": header
        case "styles.pages": pageSwitch
        case "styles.effects": EffectsSection(root: root, asking: $askingEffect)
        case "styles.gallery": gallery
        case "styles.library":
            if let dir = openDir, let openName {
                LibrarySection(number: "01", title: openName,
                               subtitle: dir.lastPathComponent == StyleLib.folder ? "Wins over the style" : "Guide, colours, type and parts",
                               dir: dir, store: store, comments: comments,
                               copyTargets: copyTargets(from: dir), onShow: { app.styleFile = $0 })
            }
        case "styles.projects": projectList
        default: EmptyView()
        }
    }

    /// What a mod needs to draw each section: only values the board already holds.
    private var snapshots: [String: [String: Any]] {
        let open = openDir?.standardizedFileURL
        let making: Any = making.map { m -> [String: Any] in
            ["name": m.name ?? NSNull(), "step": m.step, "stopped": m.stopped, "words": Self.steps[max(0, min(m.step - 1, Self.steps.count - 1))]]
        } ?? NSNull()
        let cards: [[String: Any]] = self.cards.prefix(50).map { c in
            let dir = StyleLib.style(c.name, root: root)
            return ["name": c.name, "description": c.description, "source": c.source ?? NSNull(), "new": c.isNew,
                    "dir": dir.path, "video": c.video?.path ?? NSNull(), "poster": c.poster?.path ?? NSNull(),
                    "preview": c.preview?.path ?? NSNull(), "open": dir.standardizedFileURL == open,
                    "used_by": c.usedBy.map(\.path)]
        }
        return [
            "styles.stage": ["file": app.styleFile?.path ?? NSNull()],
            "styles.header": ["title": "Styles", "page": page,
                              "subtitle": page == "effects" ? "Ready-made moments you can ask Takes to add to a video."
                                                            : "Each video picks its style on its Assets tab."],
            "styles.pages": ["pages": [["id": "styles", "title": "Styles", "count": self.cards.count, "selected": page != "effects"] as [String: Any],
                                       ["id": "effects", "title": "Effects", "count": effectCount, "selected": page == "effects"]],
                             "page": page],
            "styles.effects": ["count": effectCount],
            "styles.gallery": ["cards": cards, "count": self.cards.count, "making": making, "open": openDir?.path ?? NSNull()],
            "styles.library": ["dir": openDir?.path ?? NSNull(), "title": openName ?? NSNull(),
                               "project_only": openDir?.lastPathComponent == StyleLib.folder],
            "styles.projects": ["projects": projects.prefix(50).map { p in
                ["name": p.lastPathComponent, "path": p.path, "dir": StyleLib.project(p).path,
                 "open": StyleLib.project(p).standardizedFileURL == open] as [String: Any] }, "count": projects.count],
        ]
    }

    /// A file opened from elsewhere (a link, library action=get): open its library too, on the Styles page.
    /// An effect's own files (_library/effects) leave the open style as it is.
    private func focus(showPage: Bool = false) {
        guard let f = app.styleFile, !f.path.contains("/\(StyleLib.folder)/effects/"),
              let lib = StyleLib.root(containing: f) else { return }
        if lib != opened { opened = lib }
        if showPage { page = "styles" }
    }

    @ViewBuilder private func stage(_ url: URL) -> some View {
        let commentRoot = StyleLib.root(containing: url) ?? root
        ZStack(alignment: .topTrailing) {
            Group {
                if Asset.kind(of: url) == .image { StillReview(url: url, session: commentRoot).id(url) }
                else if Asset.kind(of: url) == .video { ReviewPlayer(url: url, session: commentRoot).id(url) }
                else if PDFStage.handles(url) { PDFStage(url: url).id(url) }
                else if DocReview.handles(url) { DocReview(url: url, root: commentRoot).id(url) }
                else { PlayerView(url: url) { _ in }.id(url) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.stage)
            Button { app.styleFile = nil } label: { StagePill(text: "Close", icon: "xmark") }
                .buttonStyle(.plain).padding(12)
                .help("Close the player (Esc)")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Styles").font(Theme.display(28)).foregroundStyle(Theme.ink)
                Text(page == "effects" ? "Ready-made moments you can ask Takes to add to a video."
                                       : "Each video picks its style on its Assets tab.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if page == "effects" {
                Button { askingEffect = true } label: { Label("New effect", systemImage: "plus") }
                    .buttonStyle(AccentButtonStyle(kind: .quiet))
                    .help("Takes makes a new effect from your example: a reel link or words")
            } else {
                Button { asking = true } label: { Label("New style", systemImage: "plus") }
                    .buttonStyle(AccentButtonStyle(kind: .quiet))
                    .help("Takes makes a new style from your example: a link, a video, an image, or words")
            }
        }
        .sheet(isPresented: $asking) {
            NewStyleSheet(example: $example, files: $dropped, busy: makingSince > 0, steps: Self.steps,
                          make: make, cancel: { asking = false })
        }
    }

    /// Styles · Effects, like the switch at the top of a video's Assets.
    private var pageSwitch: some View {
        HStack(spacing: 2) {
            pageItem("Styles", "styles", count: cards.count)
            pageItem("Effects", "effects", count: effectCount)
        }
        .padding(2)
        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
        .animation(Theme.spring, value: page)
        .task(id: root) { effectCount = EffectLib.cards(root: root).count }
        .onFilesChanged(in: StyleLib.user(root: root)) { effectCount = EffectLib.cards(root: root).count }
    }

    private func pageItem(_ title: String, _ id: String, count: Int) -> some View {
        let on = page == id
        return Button { page = id } label: {
            HStack(spacing: 6) {
                Text(title).font(Theme.sans(12.5, .medium)).foregroundStyle(on ? Theme.ink : Theme.muted)
                if count > 0 { Text("\(count)").font(Theme.mono(11)).foregroundStyle(Theme.faint) }
            }
            .padding(.horizontal, 12).frame(height: 26)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.paper)
                        .shadow(color: Theme.shadow, radius: 2, y: 1)
                        .matchedGeometryEffect(id: "page", in: pageNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(id == "effects" ? "Ready-made moments for a video. Takes uses one only when you ask for it." : "Your styles, their guides and parts")
    }

    // MARK: Gallery

    private var gallery: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 20)], alignment: .leading, spacing: 24) {
            if let m = making { makingCard(m) }
            ForEach(cards.filter { $0.name != making?.name }) { c in card(c) }
        }
    }

    // MARK: Making

    /// The style Takes is making now: its name once the folder is there, and the step it is on.
    struct Making: Equatable {
        var name: String?
        var step: Int       // 1 studies the example, 2 writes the style, 3 makes the preview
        var stopped: Bool
    }

    /// The newest style made since `since` and the step it is on. library action=create_style always makes a new
    /// folder, so its creation date finds it. Step 2 starts with the folder, step 3 when a motion
    /// part is kept (the parts come after the guide and tokens; the preview is last).
    nonisolated static func progress(root: URL, since: Date) -> (name: String?, step: Int) {
        let fm = FileManager.default
        let fresh = StyleLib.styleNames(root: root).first { n in
            let made = (try? StyleLib.style(n, root: root).resourceValues(forKeys: [.creationDateKey]))?.creationDate
            return made.map { $0 >= since.addingTimeInterval(-2) } ?? false
        }
        guard let fresh else { return (nil, 1) }
        let motion = StyleLib.style(fresh, root: root).appending(path: "assets/Motion")
        let parts = ((try? fm.contentsOfDirectory(atPath: motion.path)) ?? []).filter { !$0.hasPrefix(".") }
        return (fresh, parts.isEmpty ? 2 : 3)
    }

    private func checkMaking() {
        guard makingSince > 0 else {
            if making != nil { making = nil }
            idleSince = nil
            return
        }
        let since = Date(timeIntervalSince1970: makingSince)
        let found = Self.progress(root: root, since: since)
        // The chat goes idle for a moment between a run and a queued message: stopped only after it
        // has been idle a few seconds, and never in the first 15 (the chat may not have started).
        if app.chats.styles.running { idleSince = nil } else if idleSince == nil { idleSince = Date() }
        let stopped = idleSince.map { Date().timeIntervalSince($0) > 5 } == true && Date().timeIntervalSince(since) > 15
        let m = Making(name: found.name, step: found.step, stopped: stopped)
        if m != making { making = m }
    }

    static let steps = ["Takes studies the example", "Takes writes the style guide, the colours and the fonts",
                        "Takes builds a title card and captions, then makes a preview on a sample clip"]

    private func makingCard(_ m: Making) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // The card's shape comes from the cell, the text sits in it (2026-10-09): sized by its
            // own text, the card was squeezed to a thin column, a word per line.
            Color.clear.aspectRatio(4.0 / 5.0, contentMode: .fit).overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    if m.stopped {
                        Image(systemName: "pause.circle").font(.system(size: 22)).foregroundStyle(Theme.faint)
                        Text("Takes stopped before the preview.").font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.ink)
                        HStack(spacing: 8) {
                            Button("Open the chat") { app.chats.open = true }.buttonStyle(AccentButtonStyle(kind: .quiet))
                            Button("Close") { makingSince = 0; checkMaking() }.buttonStyle(BracketButtonStyle(active: false))
                        }
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Step \(m.step) of 3").font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.accent)
                        Text(Self.steps[m.step - 1]).font(Theme.sans(12.5)).foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("You can keep working. The card shows the style when it is ready.")
                            .font(Theme.sans(11.5)).foregroundStyle(Theme.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.accent.opacity(m.stopped ? 0 : 0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            Text(m.name ?? "New style").font(Theme.display(15)).foregroundStyle(Theme.ink).lineLimit(1)
            Text(m.stopped ? "Not finished" : "Making…").font(Theme.sans(11.5)).foregroundStyle(Theme.faint)
        }
        .contentShape(Rectangle())
        .onTapGesture { app.chats.open = true }
        .help("Takes makes this style in the Styles chat. Click to open the chat.")
    }

    /// A style: its preview, its name, and the videos that use it. The rest is in the tooltip.
    private func card(_ c: StyleCard) -> some View {
        let dir = StyleLib.style(c.name, root: root)
        let isOpen = dir.standardizedFileURL == openDir?.standardizedFileURL
        let app = app  // the menu rows run outside body
        return VStack(alignment: .leading, spacing: 10) {
            Group {
                if c.preview != nil {
                    StylePoster(video: c.video, poster: c.poster, selected: isOpen,
                                onSelect: { opened = dir },
                                onOpen: c.preview.map { p in { opened = dir; app.styleFile = p } })
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "film").font(.system(size: 22)).foregroundStyle(Theme.faint)
                        Button("Make a preview") { ask(Self.previewAsk(c.name)) }
                            .buttonStyle(AccentButtonStyle(kind: .quiet))
                            .help("Takes renders the shared sample clip in this style")
                    }
                    .frame(maxWidth: .infinity).aspectRatio(4.0 / 5.0, contentMode: .fit)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isOpen ? Theme.accent : Theme.border, lineWidth: isOpen ? 2 : 1))
                    .onTapGesture { opened = dir }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(c.name).font(Theme.display(15)).foregroundStyle(Theme.ink).lineLimit(1)
                    if c.isNew {
                        Text("New").font(Theme.sans(10, .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.accent, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    if c.usedBy.isEmpty {
                        Text("Not used yet").font(Theme.sans(11.5)).foregroundStyle(Theme.faint)
                            .lineLimit(1).fixedSize()
                    } else {
                        TakesMenuButton(help: "The videos with edits in this style. Pick one to open it.") {
                            Text("In \(c.usedBy.count) video\(c.usedBy.count == 1 ? "" : "s")").font(Theme.sans(11.5))
                                .foregroundStyle(Theme.ink).contentShape(Rectangle())
                        } content: {
                            for s in c.usedBy {
                                MenuButton(s.lastPathComponent, icon: "film") { app.board = nil; app.go(s) }
                            }
                        }
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                    if c.isNew {
                        Button("Keep") { StyleLib.keep(c.name, root: root); scan() }
                            .buttonStyle(BracketButtonStyle(active: false))
                            .help("Keep this style. It loses the New mark.").fixedSize()
                        Button("Trash") { trash(c) }
                            .buttonStyle(BracketButtonStyle(active: false))
                            .help("Move this style to the Trash").fixedSize()
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { opened = dir }
        .help([c.description, c.source.map { "From \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        .takesContextMenu {
            MenuButton("Show in Finder", icon: "folder") { NSWorkspace.shared.revealSoon([dir]) }
            if let p = c.preview { MenuButton("Open to comment on it", icon: "text.bubble") { opened = dir; app.styleFile = p } }
            if c.preview != nil { MenuButton("Render the preview again", icon: "arrow.clockwise") { ask(Self.previewAsk(c.name)) } }
            MenuDivider()
            MenuButton("Move to Trash", icon: "trash", danger: true) { trash(c) }
        }
    }

    private var projectList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "looks only one project has")
            ForEach(projects, id: \.self) { p in
                let dir = StyleLib.project(p)
                Button { opened = dir } label: {
                    HStack {
                        Image(systemName: "folder").foregroundStyle(Theme.faint)
                        Text(p.lastPathComponent).font(Theme.sans(12.5)).foregroundStyle(Theme.ink)
                        Spacer()
                    }
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .background(dir.standardizedFileURL == openDir?.standardizedFileURL ? Theme.accentSoft : Theme.surface,
                                in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Actions

    private func make() {
        let x = (dropped.map(\.path) + [example]).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !x.isEmpty else { return }
        ask(Self.makeAsk(x))
        example = ""
        dropped = []
        asking = false
        makingSince = Date().timeIntervalSince1970
        checkMaking()
    }

    /// What the Styles chat hears for a new style. The welcome's "Your own" sends it too.
    static func makeAsk(_ example: String) -> String {
        """
        Make a new style from this example: \(example)
        Call library action=create_style (name it yourself, 1-3 words) and follow every step it returns: the guide, the \
        tokens, the parts (each kept with library action=save), and preview.mp4 + preview.png from the shared sample.
        """
    }

    /// The new style has its preview: the Making card becomes the style's own card.
    private func finishMaking(_ found: [StyleCard]) {
        guard let name = making?.name, let c = found.first(where: { $0.name == name }), c.video != nil else { return }
        makingSince = 0
        checkMaking()
        opened = StyleLib.style(name, root: root)
        app.show(toast: "\(name) is ready")
    }

    static func previewAsk(_ name: String) -> String {
        "Render preview.mp4 and preview.png for my style \(name): the shared sample clip (library action=get gives its path) with this style's title card, a caption and the lower third on it."
    }

    private func ask(_ text: String) {
        app.chats.styles.send(text, title: "Styles", onStage: nil)
        app.chats.open = true
    }

    private func trash(_ c: StyleCard) {
        let dir = StyleLib.style(c.name, root: root)
        if let f = app.styleFile, f.path.hasPrefix(dir.path + "/") { app.styleFile = nil }
        try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        if opened == dir { opened = nil }
        app.show(toast: "\(c.name) moved to the Trash")
        scan()
    }

    private func scan() {
        names = StyleLib.styleNames(root: root)
        projects = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { p in
                guard p.hasDirectoryPath, !p.lastPathComponent.hasPrefix("_") else { return false }
                let items = (try? FileManager.default.contentsOfDirectory(atPath: StyleLib.project(p).path)) ?? []
                return items.contains { $0 != "project.json" && !$0.hasPrefix(".") }
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        checkMaking()
        if let openDir {
            store.scan(openDir)
            comments.load(openDir)
        }
        let r = root
        Task {
            let found = await Task.detached(priority: .utility) { StyleLib.cards(root: r) }.value
            if found != cards { cards = found }
            finishMaking(found)
        }
    }

    /// Other libraries a file can go to: every style, then every project's own library.
    private func copyTargets(from dir: URL) -> [(name: String, dir: URL)] {
        let all = names.map { ("Style: \($0)", StyleLib.style($0, root: root)) }
            + projects.map { ("Only \($0.lastPathComponent)", StyleLib.project($0)) }
        return all.filter { $0.1.standardizedFileURL != dir.standardizedFileURL }
    }
}

/// "Style [Magazine ▾] · from the project": the style one video uses, on its Assets tab.
struct StyleChip: View {
    @Environment(AppModel.self) var app
    var doc: SessionDoc
    var showLink = false
    @State private var names: [String] = []

    private var projectURL: URL { doc.url.deletingLastPathComponent() }
    private var rootURL: URL { projectURL.deletingLastPathComponent() }
    /// Read from disk on appear and on changes, not in every draw (it lists the styles folder).
    @State private var projectStyle: String?
    private var own: String? { doc.meta.style.flatMap { names.contains($0) ? $0 : nil } }

    var body: some View {
        HStack(spacing: 8) {
            Text("Style").font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.faint)
            if names.isEmpty {
                Text("none yet").font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
            } else {
                let own = own, projectStyle = projectStyle, names = names
                TakesMenuButton(help: "The style Takes edits this video in") {
                    // Our own label: the system button drew dark text on the dark theme (2026-10-06).
                    HStack(spacing: 4) {
                        Text(own ?? projectStyle ?? "none").font(Theme.sans(12.5, .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.muted)
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(Theme.hover, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                } content: {
                    MenuButton("Same as the project (\(projectStyle ?? "none"))", icon: "folder", checked: own == nil) { set(nil) }
                    MenuDivider()
                    for n in names {
                        MenuButton(n, icon: "paintpalette", checked: n == own) { set(n) }
                    }
                    if let own, own != projectStyle {
                        MenuDivider()
                        MenuButton("Use \(own) for All of \(projectURL.lastPathComponent)", icon: "square.stack") {
                            StyleLib.choose(own, project: projectURL)
                            readProjectStyle()
                            set(nil)
                        }
                    }
                }
                .fixedSize()
                Text(own == nil ? "from the project" : "this video only")
                    .font(Theme.sans(11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 0)
            if showLink {
                Button { app.board = .styles } label: { Text("styles") }
                    .buttonStyle(BracketButtonStyle(active: false))
                    .help("See every style side by side")
            }
        }
        .onAppear { names = StyleLib.styleNames(root: rootURL); readProjectStyle() }
        .onFilesChanged(in: StyleLib.user(root: rootURL)) { names = StyleLib.styleNames(root: rootURL); readProjectStyle() }
        .onFilesChanged(in: projectURL) { readProjectStyle() }
    }

    private func readProjectStyle() {
        let s = StyleLib.chosen(project: projectURL, root: rootURL)
        if s != projectStyle { projectStyle = s }
    }

    private func set(_ name: String?) {
        doc.meta.style = name
        doc.save()
    }
}

struct LibrarySection: View {
    @Environment(AppModel.self) var app
    let number: String
    let title: String
    let subtitle: String
    let dir: URL
    @ObservedObject var store: LibraryStore
    @ObservedObject var comments: CommentStore
    let copyTargets: [(name: String, dir: URL)]
    /// Plays or reads a file. Default: the stage.
    var onShow: ((URL) -> Void)? = nil
    @State private var picked: [String: URL] = [:]   // item id -> the version on show

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(Theme.display(20)).foregroundStyle(Theme.ink)
                Text(subtitle).font(Theme.sans(12)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
            }
            .takesContextMenu {
                if store.exists { MenuButton("Show in Finder", icon: "folder") { NSWorkspace.shared.revealSoon([dir]) } }
            }
            if !store.hasContent {
                empty
            } else {
                guide
                if store.hasTokens { tokens }
                ForEach(store.groups, id: \.name) { g in group(g.name, g.items) }
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Empty. Ask Takes to build it, or to copy from another library.")
                .font(Theme.sans(12.5)).foregroundStyle(Theme.ink)
            Text("README.md style guide · tokens.json colours and type · assets/<Group>/ logos, icons, motion")
                .font(Theme.mono(10.5)).foregroundStyle(Theme.muted)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accentSoft)
        .builderBorder()
    }

    private func open(_ path: String) -> Int { comments.on(path).filter(\.open).count }

    // MARK: Style guide

    @ViewBuilder private var guide: some View {
        if let readme = store.readme {
            let url = dir.appending(path: "README.md")
            let app = app  // the right-click rows run outside body
            Button { show(url) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Label("Style guide", systemImage: "text.book.closed").font(Theme.sans(12, .semibold))
                            .foregroundStyle(Theme.accentInk)
                        Spacer()
                        badge(open("README.md"))
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                    }
                    Text(Self.preview(readme)).font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                        .lineSpacing(2).lineLimit(3).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .background(app.preview == url ? Theme.accentSoft : Theme.surface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Read and comment on README.md")
            .takesContextMenu { fileMenu(url, "README.md", app) }
        }
    }

    /// The first lines of prose, without Markdown marks. The "# Name style" title is left out: the
    /// section heading above the card names the style already (2026-11-07).
    static func preview(_ md: String) -> String {
        md.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("|") && !$0.hasPrefix("---") && !$0.hasPrefix("# ") }
            .prefix(5)
            .map { $0.replacingOccurrences(of: #"^[#>*\-\s]+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "") }
            .joined(separator: "\n")
    }

    // MARK: Tokens

    private var tokens: some View {
        let url = dir.appending(path: "tokens.json")
        let app = app
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Colours and type", systemImage: "swatchpalette").font(Theme.sans(12, .semibold)).foregroundStyle(Theme.accentInk)
                Spacer()
                badge(open("tokens.json"))
                Button { show(url) } label: { Text("tokens.json").font(Theme.sans(11.5)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.faint)
                    .help("Read and comment on the raw tokens")
            }
            if !store.swatches.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 58, maximum: 72), spacing: 10)], alignment: .leading, spacing: 12) {
                    ForEach(store.swatches, id: \.self) { s in
                        VStack(spacing: 5) {
                            Circle()
                                .fill(s.color ?? .clear)
                                // Stronger than a hairline, so a colour near the page (ink in dark mode) still shows.
                                .overlay(Circle().strokeBorder(Theme.faint.opacity(0.45)))
                                .overlay { if s.color == nil { Text("?").font(Theme.sans(10)).foregroundStyle(Theme.muted) } }
                                .frame(width: 30, height: 30)
                            Text(s.name).font(Theme.sans(10.5)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .help(s.usage.isEmpty ? "\(s.name) \(s.value)" : "\(s.name) \(s.value)\n\(s.usage)")
                    }
                }
            }
            if !store.type.isEmpty {
                Divider().overlay(Theme.border)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.type, id: \.self) { t in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(t.name).font(Theme.sans(11)).foregroundStyle(Theme.faint).frame(width: 64, alignment: .leading)
                                .lineLimit(1)
                            Text("Four days and 75 updates")
                                .font(Font(Self.font(t)))
                                .foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .help("\(t.family) · \(Int(t.size))px · \(t.weight)\(NSFont(name: t.family, size: 12) == nil && NSFontManager.shared.font(withFamily: t.family, traits: [], weight: 5, size: 12) == nil ? " · font not installed" : "")")
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
        .takesContextMenu { fileMenu(url, "tokens.json", app) }
    }

    static func font(_ t: TypeSample) -> NSFont {
        let size = min(22, max(11, t.size))
        // NSFontManager weights run 0-15; 5 is regular, 9 is bold.
        let w = t.weight >= 700 ? 9 : t.weight >= 600 ? 8 : t.weight >= 500 ? 6 : t.weight <= 300 ? 3 : 5
        return NSFontManager.shared.font(withFamily: t.family, traits: [], weight: w, size: size)
            ?? NSFont(name: t.family, size: size) ?? .systemFont(ofSize: size)
    }

    // MARK: Assets

    private func group(_ name: String, _ items: [LibItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(name.capitalized).font(Theme.sans(12, .semibold)).foregroundStyle(Theme.accentInk)
                Text("\(items.count)").font(Theme.sans(11.5)).foregroundStyle(Theme.faint)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 220), spacing: 12)], alignment: .leading, spacing: 14) {
                ForEach(items) { item in tile(item) }
            }
        }
    }

    private func shown(_ item: LibItem) -> Asset {
        item.versions.first { $0.url == picked[item.id] } ?? item.latest
    }

    private func tile(_ item: LibItem) -> some View {
        let a = shown(item)
        let path = "assets/\(item.group)/"
        let openCount = item.versions.reduce(0) { $0 + open(path + $1.name) }
        let app = app
        return VStack(alignment: .leading, spacing: 5) {
            AssetTile(asset: Asset(url: a.url, group: item.group, name: item.name, size: a.size, modified: a.modified),
                      selected: app.preview == a.url, openComments: openCount)
                // Show on the first click, not after the double-click interval.
                .gesture(TapGesture(count: 2).onEnded { NSWorkspace.shared.openSoon(a.url) })
                .simultaneousGesture(TapGesture().onEnded { if NSApp.firstClick { show(a.url) } })
                .onDrag { NSItemProvider(contentsOf: a.url) ?? NSItemProvider() }
                .takesContextMenu { fileMenu(a.url, path + a.name, app) }
            if let n = store.notes[path + a.name], !n.note.isEmpty {
                Text(n.note).font(Theme.sans(11)).foregroundStyle(Theme.muted).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(n.from.map { "\(n.note)\nFrom \($0)" } ?? n.note)
            }
            if item.versions.count > 1 {
                HStack(spacing: 3) {
                    ForEach(item.versions, id: \.url) { v in
                        let on = v.url == a.url
                        Button { picked[item.id] = v.url; show(v.url) } label: {
                            Text(StyleLib.split(v.name).version.map { "v\($0)" } ?? "–")
                                .font(Theme.mono(9.5, on ? .bold : .regular))
                                .foregroundStyle(on ? Color.white : Theme.muted)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(on ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                        }
                        .buttonStyle(.plain)
                        .help(open(path + v.name) > 0 ? "\(v.name) · \(open(path + v.name)) open" : v.name)
                    }
                }
            }
        }
    }

    private func show(_ url: URL) {
        Perf.mark("style asset")
        if let onShow { onShow(url); return }
        switch Asset.kind(of: url) {
        case .video, .image, .audio: app.preview = url
        case .other: if DocReview.handles(url) || PDFStage.handles(url) { app.preview = url } else { NSWorkspace.shared.openSoon(url) }
        }
    }

    private func badge(_ n: Int) -> some View {
        Group {
            if n > 0 {
                Label("\(n)", systemImage: "text.bubble.fill").font(Theme.mono(10, .medium))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.white)
                    .help("\(n) open comment\(n == 1 ? "" : "s") for Takes")
            }
        }
    }

    // MARK: Menu

    /// A library file's right-click rows (Takes menu kit, 2026-10-11).
    @MenuBuilder private func fileMenu(_ url: URL, _ rel: String, _ app: AppModel) -> [MenuItem] {
        MenuButton("Open", icon: "arrow.up.forward.app") { NSWorkspace.shared.openSoon(url) }
        MenuButton("Reveal in Finder", icon: "folder") { NSWorkspace.shared.revealSoon([url]) }
        MenuButton("Copy Path", icon: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
        MenuDivider()
        MenuGroup("Copy to Library", icon: "square.on.square") {
            for t in copyTargets {
                MenuButton(t.name, icon: "books.vertical") { copy(url, rel, to: t.dir, name: t.name) }
            }
        }
        MenuDivider()
        MenuButton("Move to Trash", icon: "trash", danger: true) {
            if app.preview == url { app.preview = nil }
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            store.scan(dir)
        }
    }

    /// Copies one file to the same place in another library. Never overwrites.
    private func copy(_ url: URL, _ rel: String, to lib: URL, name: String) {
        let target = lib.appending(path: rel)
        if FileManager.default.fileExists(atPath: target.path) {
            app.show(toast: rel == "tokens.json" ? "\(name) has tokens. Ask Takes to merge them."
                                                 : "\(name) already has \(url.lastPathComponent)")
            return
        }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
            app.show(toast: "Copied to \(name)")
        } catch {
            app.show(toast: "Could not copy: \(error.localizedDescription)")
        }
    }
}

// MARK: - Text review

/// A text file (a style guide, tokens) in the stage: read it, select text, comment for Claude.
struct DocReview: View {
    @Environment(AppModel.self) var app
    let url: URL
    let root: URL
    @StateObject private var store = CommentStore()
    @State private var text = ""
    @State private var selection = ""
    @State private var draft: ReviewPlayer.Draft?
    @State private var focused: String?
    @State private var reveal: (quote: String, token: Int)?

    static let kinds: Set<String> = ["md", "markdown", "txt", "json", "css", "html", "svg", "js", "ts", "yaml", "yml"]
    static func handles(_ url: URL) -> Bool { kinds.contains(url.pathExtension.lowercased()) }

    private var file: String { CommentStore.path(of: url, in: root) }
    private var comments: [Comment] { store.on(file) }

    var body: some View {
        VStack(spacing: 0) {
            ScriptCommentList(comments: comments, focused: focused) { c in
                withAnimation(Theme.motion) { draft = nil; focused = c.id }
                if let q = c.quote { reveal = (q, (reveal?.token ?? 0) + 1) }
            }
            Prompter(text: .constant(text), contentKey: url.path, fontSize: 16, scrolling: false, speed: 0,
                     editable: false, resetToken: 0,
                     highlights: comments.filter(\.open).compactMap(\.quote), reveal: reveal,
                     onSelect: { selection = $0 }, onComment: start)
                .overlay(alignment: .bottomLeading) { card.padding(12) }
            bar
        }
        .environment(\.colorScheme, .dark)
        .task(id: url) { load() }
        .onAppear { store.load(root) }
        .onFilesChanged(in: root) { load(); store.load(root) }
        .onExitCommand { withAnimation(Theme.motion) { if draft != nil { draft = nil } else { focused = nil } } }
    }

    private func load() {
        let fresh = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if fresh != text { text = fresh }
    }

    private func start() {
        guard !selection.isEmpty else { return }
        withAnimation(Theme.motion) { focused = nil; draft = ReviewPlayer.Draft(quote: selection, timed: false) }
    }

    @ViewBuilder private var card: some View {
        if let d = draft {
            Composer(draft: Composer.bind($draft, d),
                     onSend: {
                         let t = (draft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                         guard !t.isEmpty, let q = draft?.quote else { return }
                         if let c = store.add(script: file, quote: q, text: t) { app.show(toast: "Comment \(c.id) saved for Takes") }
                         withAnimation(Theme.motion) { draft = nil }
                     },
                     onCancel: { withAnimation(Theme.motion) { draft = nil } },
                     onArea: {})
        } else if let id = focused, let i = comments.firstIndex(where: { $0.id == id }) {
            let c = comments[i]
            CommentCard(comment: c, number: i + 1,
                        onEdit: { store.setText(id, $0) },
                        onResolve: { store.setResolved(id, c.open) },
                        onDelete: { store.delete(id); focused = nil },
                        onClose: { withAnimation(Theme.motion) { focused = nil } },
                        onJump: { app.jump(to: root.appending(path: $0), at: $1) })
        }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            Text(file).font(Theme.mono(10.5, .medium)).foregroundStyle(.white.opacity(0.85))
                .lineLimit(1).truncationMode(.middle).help(url.path)
            Spacer()
            Button(action: start) {
                HStack(spacing: 5) {
                    Image(systemName: "text.bubble")
                    Text("Comment")
                }
                .font(Theme.mono(11, .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Theme.accent.opacity(selection.isEmpty ? 0.35 : 1), in: RoundedRectangle(cornerRadius: Theme.radius))
                .foregroundStyle(.white.opacity(selection.isEmpty ? 0.6 : 1))
            }
            .buttonStyle(.plain)
            .disabled(selection.isEmpty)
            .help("Select text, then comment on it for Takes")
            Button { app.preview = nil } label: {
                Image(systemName: "xmark").font(.system(size: 13)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
            .help(app.camera.paused ? "Close" : "Back to the live camera")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.stage)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }
}

/// A style's preview in the gallery: preview.png (the best frame), with a play mark and the length.
/// Without a png, a frame from the middle of the clip: the first one is usually a blank title card.
/// Hover plays the clip in place, muted; a click turns the sound on or off. No player opens.
struct StylePoster: View {
    let video: URL?
    let poster: URL?
    let selected: Bool
    /// Width over height: 4:5 for a style, 9:16 for an effect.
    var aspect: CGFloat = 4.0 / 5.0
    var onSelect: () -> Void = {}
    /// Opens the preview big, to comment on it (2026-10-09): the hover button or a double-click.
    var onOpen: (() -> Void)?
    @State private var image: NSImage?
    @State private var duration: Double?
    @State private var hover = false
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var sound = false

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(Theme.stage)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                        .scaleEffect(hover && player == nil ? 1.03 : 1)
                        .animation(.easeOut(duration: 0.5), value: hover)
                        .transition(.opacity)
                }
            }
            .overlay {
                if let player, hover {
                    StylePlayerLayer(player: player).transition(.opacity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if video != nil {
                    HStack(spacing: 6) {
                        Image(systemName: hover ? (sound ? "speaker.wave.2.fill" : "speaker.slash.fill") : "play.fill")
                            .font(.system(size: 9, weight: .bold))
                            .contentTransition(.symbolEffect(.replace))
                        if hover {
                            Text(sound ? "Sound on" : "Click for sound").font(Theme.sans(11, .semibold))
                        } else if let duration {
                            Text(Self.time(duration)).font(Theme.sans(11, .semibold)).monospacedDigit()
                        }
                    }
                    // On a white pill in light and dark: a fixed dark ink, not the theme's.
                    .foregroundStyle(Color(white: 0.1))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.white.opacity(hover ? 1 : 0.88), in: Capsule())
                    .padding(10)
                }
            }
            .overlay(alignment: .topTrailing) {
                if hover, let onOpen {
                    Button(action: onOpen) { StagePill(text: "Open", icon: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(.plain).padding(10)
                        .help("Open the preview to watch it big and comment on it")
                        .transition(.opacity)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 2 : 1))
            .shadow(color: Theme.shadow, radius: hover ? 14 : 8, y: hover ? 6 : 3)
            .animation(Theme.motion, value: hover)
            .animation(Theme.motion, value: sound)
            .contentShape(Rectangle())
            .onHover { h in
                hover = h
                h ? play() : stop()
            }
            .onTapGesture(count: 2) { onOpen?() }
            .onTapGesture {
                onSelect()
                guard let player else { return }
                sound.toggle()
                player.isMuted = !sound
            }
            .onDisappear(perform: stop)
            .task(id: [poster, video]) { await load() }
            .help(video == nil ? "" : "Hover to play. Click for sound. Double-click to open it and comment.")
    }

    private func play() {
        guard let video else { return }
        if player == nil {
            let p = AVQueuePlayer()
            looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: video))
            player = p
        }
        player?.isMuted = !sound
        player?.seek(to: .zero)
        player?.play()
    }

    private func stop() {
        player?.pause()
        // Let go of the player: each card hovered once kept its looper and decoded copies.
        looper = nil
        player = nil
        sound = false
    }

    private func load() async {
        // A poster file decodes while the clip's length loads; a frame from the clip needs the length.
        let decode = poster.map { p in Task.detached(priority: .utility) { NSImage(contentsOf: p) } }
        if let video {
            let asset = AVURLAsset(url: video)
            if let d = try? await asset.load(.duration) { duration = d.seconds.isFinite ? d.seconds : nil }
        }
        let still: NSImage?
        if let decode {
            still = await decode.value
        } else if let video {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 800, height: 800)
            let at = CMTime(seconds: (duration ?? 2) * 0.6, preferredTimescale: 600)
            still = (try? await gen.image(at: at).image).map { NSImage(cgImage: $0, size: .zero) }
        } else { still = nil }
        // A new preview.mp4: drop the old player so the next hover plays the new file.
        player?.pause(); player = nil; looper = nil
        withAnimation(Theme.motion) { image = still }
    }

    private static func time(_ s: Double) -> String {
        let t = Int(s.rounded())
        return "\(t / 60):\(String(format: "%02d", t % 60))"
    }
}

struct StylePlayerLayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        v.layer = layer
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        (v.layer as? AVPlayerLayer)?.player = player
    }
}

/// "New style": a stage where each dropped video or image pops in as a small card, one field for a
/// link or words, three ideas, and, the first time, what happens after Make it.
struct NewStyleSheet: View {
    @Binding var example: String
    /// Dropped or chosen videos and images, in order. A path never goes into the field.
    @Binding var files: [URL]
    /// A style is being made: one at a time.
    let busy: Bool
    let steps: [String]
    let make: () -> Void
    let cancel: () -> Void
    /// The sheet explained what happens once. After that it shows the steps only on a click.
    @AppStorage("styleSheetSeen") private var seen = false
    @State private var showSteps = false
    @State private var over = false
    @FocusState private var typing: Bool

    static let most = 3
    private static let ideas = ["Yellow captions, black cards", "Magazine, serif titles", "Fast cuts, bold words"]

    private var words: String { example.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var link: StyleLink? { StyleLink(in: example) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New style").font(Theme.display(22)).foregroundStyle(Theme.ink)
                Text("Show Takes a look you like. Takes turns it into a style that every video can use.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            stage
            field
            VStack(alignment: .leading, spacing: 8) {
                Text("Or start from").font(Theme.sans(11.5)).foregroundStyle(Theme.faint)
                HStack(spacing: 8) {
                    ForEach(Array(Self.ideas.enumerated()), id: \.offset) { i, idea in
                        StyleIdeaTile(text: idea, look: i) { example = idea }
                    }
                }
            }
            if !seen || showSteps {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What happens next").font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink)
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)").font(Theme.sans(11, .bold)).foregroundStyle(Theme.accent)
                                .frame(width: 18, height: 18).background(Theme.accentSoft, in: Circle())
                            Text(step).font(Theme.sans(12)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text("This runs in the Styles chat. You can keep working while it runs. Then comment on the preview and Takes changes the style.")
                        .font(Theme.sans(11.5)).foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack {
                if seen && !showSteps {
                    Button("What happens next?") { showSteps = true }.buttonStyle(.plain)
                        .font(Theme.sans(12)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(AccentButtonStyle(kind: .quiet))
                    .keyboardShortcut(.cancelAction)
                Button("Make it", action: submit).buttonStyle(AccentButtonStyle(kind: .accent))
                    .disabled((files.isEmpty && words.isEmpty) || busy)
                    .help(busy ? "Takes is making a style. Wait until it is ready." : "")
            }
        }
        .padding(24)
        .frame(width: 500)
        .background(Theme.paper)
        .onDrop(of: [.fileURL], isTargeted: $over) { providers in
            Self.urls(from: providers) { add([$0]) }
            return true
        }
        .onAppear { typing = true }
    }

    // MARK: Stage

    private var stage: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return ZStack {
            if files.isEmpty && link == nil {
                VStack(spacing: 14) {
                    HStack(alignment: .bottom, spacing: 10) {
                        StyleGhostCard(icon: "play.fill", tilt: -8, delay: 0, big: false)
                        StyleGhostCard(icon: "photo", tilt: 0, delay: 0.3, big: true)
                        StyleGhostCard(icon: "link", tilt: 8, delay: 0.6, big: false)
                    }
                    .frame(height: 84, alignment: .bottom)
                    VStack(spacing: 5) {
                        Text(over ? "Let go to add it" : "Drop a video or an image")
                            .font(Theme.sans(13.5, .semibold)).foregroundStyle(Theme.ink)
                        HStack(spacing: 4) {
                            Button("choose a file", action: choose).buttonStyle(.plain)
                                .underline().foregroundStyle(Theme.muted)
                            Text("· or paste a link below").foregroundStyle(Theme.faint)
                        }
                        .font(Theme.sans(12))
                    }
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 12) {
                    ForEach(files, id: \.self) { url in
                        StyleDropCard(url: url) { remove(url) }.transition(.styleDrop)
                    }
                    if let link { StyleLinkCard(link: link).transition(.styleDrop) }
                    if files.count < Self.most {
                        Button(action: choose) {
                            Image(systemName: "plus").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.faint)
                                .frame(width: 44, height: 168)
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Add another video or image")
                    }
                }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 236)
        .background(shape.fill(over ? Theme.accentSoft : Theme.surface))
        .overlay(shape.strokeBorder(over ? Theme.accent : Theme.border, lineWidth: 1))
        .shadow(color: Theme.accent.opacity(over ? 0.25 : 0), radius: 10)
        .clipShape(shape.inset(by: -12))
        .animation(Theme.spring, value: files)
        .animation(Theme.spring, value: link)
        .animation(Theme.motion, value: over)
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: link == nil ? "pencil" : "link").font(.system(size: 13)).foregroundStyle(Theme.faint)
                .frame(width: 16)
            TextField("Paste a link, or say what you like about it", text: $example, axis: .vertical)
                .textFieldStyle(.plain).font(Theme.sans(13)).foregroundStyle(Theme.ink)
                .lineLimit(2...4).focused($typing)
                .onSubmit(submit)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(shape.fill(Theme.surface))
        .overlay(shape.strokeBorder(typing ? Theme.accent : Theme.border, lineWidth: 1))
        .shadow(color: Theme.accent.opacity(typing ? 0.18 : 0), radius: 4)
        .animation(Theme.motion, value: typing)
    }

    // MARK: Actions

    private func add(_ urls: [URL]) {
        withAnimation(Theme.spring) {
            for url in urls where files.count < Self.most && !files.contains(url) {
                let kind = Asset.kind(of: url)
                if kind == .video || kind == .image { files.append(url) }
            }
        }
    }

    private func remove(_ url: URL) {
        withAnimation(Theme.spring) { files.removeAll { $0 == url } }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .image]
        panel.message = "Pick a video or an image with a look you like"
        panel.begin { if $0 == .OK { add(panel.urls) } }
    }

    private func submit() {
        guard !busy, !files.isEmpty || !words.isEmpty else { return }
        seen = true
        make()
    }

    /// Dropped files, one call each.
    static func urls(from providers: [NSItemProvider], _ add: @escaping @MainActor (URL) -> Void) {
        for p in providers {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in add(url) }
            }
        }
    }
}

/// The first link in the field, named after its site.
struct StyleLink: Equatable {
    let site: String
    let address: String

    init?(in text: String) {
        guard let r = text.range(of: #"https?://\S+"#, options: .regularExpression),
              let host = URL(string: String(text[r]))?.host?.replacingOccurrences(of: "www.", with: "") else { return nil }
        address = String(text[r]).replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        site = host.contains("tiktok") ? "TikTok" : host.contains("instagram") ? "Instagram reel"
            : host.contains("youtu") ? "YouTube" : host
    }
}

/// A dropped file pops in: it rises, grows a little too far, tilts and settles.
private struct StyleDropIn: ViewModifier {
    let away: Bool
    func body(content: Content) -> some View {
        content.scaleEffect(away ? 0.55 : 1).rotationEffect(.degrees(away ? -8 : 0))
            .offset(y: away ? 18 : 0).opacity(away ? 0 : 1)
    }
}

extension AnyTransition {
    static var styleDrop: AnyTransition {
        .asymmetric(insertion: .modifier(active: StyleDropIn(away: true), identity: StyleDropIn(away: false)),
                    removal: .scale(scale: 0.8).combined(with: .opacity))
    }
}

/// An empty stage: three soft cards that float, for a video, an image and a link.
private struct StyleGhostCard: View {
    let icon: String
    let tilt: Double
    let delay: Double
    let big: Bool
    @State private var up = false

    var body: some View {
        RoundedRectangle(cornerRadius: big ? 10 : 9, style: .continuous)
            .fill(Theme.paper)
            .overlay(RoundedRectangle(cornerRadius: big ? 10 : 9, style: .continuous).strokeBorder(Theme.border, lineWidth: 1.5))
            .overlay(Image(systemName: icon).font(.system(size: big ? 17 : 14)).foregroundStyle(big ? Theme.muted : Theme.faint))
            .frame(width: big ? 56 : 46, height: big ? 80 : 68)
            .rotationEffect(.degrees(tilt))
            .offset(y: up ? -4 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true).delay(delay)) { up = true }
            }
            .accessibilityHidden(true)
    }
}

/// A dropped video or image: its picture, its length, and an x on hover.
private struct StyleDropCard: View {
    let url: URL
    let remove: () -> Void
    @State private var image: NSImage?
    @State private var length: Double?
    @State private var hover = false

    private var isVideo: Bool { Asset.kind(of: url) == .video }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            Color.black
            if let image {
                Image(nsImage: image).resizable().scaledToFill().frame(width: 112, height: 168).clipped()
            }
            HStack(spacing: 4) {
                if isVideo { Image(systemName: "play.fill").font(.system(size: 8)) }
                Text(isVideo ? length.map(Self.clock) ?? "Video" : "Image").lineLimit(1)
            }
            .font(Theme.sans(10, .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(6)
        }
        .frame(width: 112, height: 168)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08)))
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22).background(.black.opacity(0.6), in: Circle())
            }
            .buttonStyle(.plain).padding(6).opacity(hover ? 1 : 0)
            .help("Remove")
        }
        .shadow(color: Theme.shadow, radius: 12, y: 6)
        .onHover { hover = $0 }
        .animation(Theme.motion, value: hover)
        .help(url.lastPathComponent)
        .task(id: url) {
            image = await Thumbs.shared.image(Asset.at(url))
            if isVideo { length = await Thumbs.shared.duration(Asset.at(url)) }
        }
    }

    static func clock(_ s: Double) -> String {
        let n = Int(s.rounded())
        return String(format: "%d:%02d", n / 60, n % 60)
    }
}

/// A pasted link, shown on the stage like a file.
private struct StyleLinkCard: View {
    let link: StyleLink

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "link").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.paper)
                .frame(width: 34, height: 34).background(Theme.ink, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(link.site).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            Text(link.address).font(Theme.sans(11)).foregroundStyle(Theme.faint).lineLimit(4)
            Spacer(minLength: 0)
            Text("Takes downloads it").font(Theme.sans(10.5)).foregroundStyle(Theme.accentInk)
        }
        .padding(12)
        .frame(width: 150, height: 168, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
        .shadow(color: Theme.shadow, radius: 12, y: 6)
    }
}

/// An idea with a small picture of its look.
private struct StyleIdeaTile: View {
    let text: String
    let look: Int
    let pick: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 7) {
                picture.frame(maxWidth: .infinity).frame(height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(text).font(Theme.sans(11.5)).foregroundStyle(Theme.ink)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .background(hover ? Theme.hover : Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .offset(y: hover ? -1 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .onHover { hover = $0 }
        .animation(Theme.motion, value: hover)
    }

    @ViewBuilder private var picture: some View {
        switch look {
        case 0:
            Color(white: 0.06).overlay(Text("YELLOW").font(.system(size: 11, weight: .heavy)).foregroundStyle(.black)
                .padding(.horizontal, 5).padding(.vertical, 1).background(Color(red: 1, green: 0.83, blue: 0.23)))
        case 1:
            Color(red: 0.94, green: 0.91, blue: 0.85).overlay(Text("Aa").font(.system(size: 19, design: .serif))
                .foregroundStyle(Color(red: 0.42, green: 0.12, blue: 0.12)))
        default:
            Theme.accent.overlay(Text("BOLD").font(.system(size: 15, weight: .black)).foregroundStyle(.white))
        }
    }
}
