import AVFoundation
import AppKit
import SwiftUI

// Previews in the chat (2026-09-30). A line of Claude's reply that is only a file path or only a
// LinkedIn or X post link shows as a card: a video or image with its frame, a post with its text
// and numbers. Click a file to open it in Takes; click a post to open it on the platform.
// The system prompt (Chat.swift) tells Claude to write references this way.

enum ChatPiece: Equatable {
    case text(String)
    case file(URL)
    case post(URL)
}

/// One block of a reply's text (ChatRefs.blocks).
enum ChatBlock: Equatable {
    case text([String])
    case heading(Int, String)
    case list([ChatListItem])
    case table([[String]])
    case code(String)
    case quote(String)
    case rule
}

/// A list item; `mark` is "1." for a numbered item, nil for a bullet.
struct ChatListItem: Equatable {
    var depth: Int
    var mark: String?
    var text: String
}

enum ChatRefs {
    /// What Claude is told, in both chats.
    static let howTo = """
    To show the user a file (an edit, a take, a still, a thumbnail, a post file), put its absolute \
    path alone on its own line. To show a published LinkedIn or X post, put its URL alone on its \
    own line. The panel turns each such line into a preview card the user can click, so whenever you \
    name a specific video, image or post, add its line right after.
    """

    /// `split` for the views, remembered per text: the same reply redraws often.
    @MainActor static func pieces(_ text: String) -> [ChatPiece] {
        if let hit = splitCache[text] { return hit }
        if splitCache.count > 500 { splitCache.removeAll(keepingCapacity: true) }
        let p = split(text)
        splitCache[text] = p
        return p
    }
    @MainActor private static var splitCache: [String: [ChatPiece]] = [:]

    /// Splits a reply into text and reference lines. `isFile` is injectable for tests.
    static func split(_ text: String, isFile: (String) -> Bool = ChatRefs.isFile) -> [ChatPiece] {
        var pieces: [ChatPiece] = []
        var buffer: [String] = []
        func flush() {
            let t = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !t.trimmingCharacters(in: .whitespaces).isEmpty { pieces.append(.text(t)) }
            buffer = []
        }
        for line in text.components(separatedBy: "\n") {
            if let ref = reference(line, isFile: isFile) {
                flush()
                pieces.append(ref)
            } else {
                buffer.append(line)
            }
        }
        flush()
        return pieces
    }

    /// A line that is only a path or a post link, in backticks, angle brackets or a markdown link.
    static func reference(_ line: String, isFile: (String) -> Bool) -> ChatPiece? {
        var s = line.trimmingCharacters(in: .whitespaces)
        for bullet in ["- ", "* ", "• "] where s.hasPrefix(bullet) { s = String(s.dropFirst(bullet.count)) }
        if s.hasPrefix("["), s.hasSuffix(")"), let mid = s.range(of: "](") {
            s = String(s[mid.upperBound..<s.index(before: s.endIndex)])
        }
        for (open, close) in [("`", "`"), ("<", ">")] where s.hasPrefix(open) && s.hasSuffix(close) && s.count > 2 {
            s = String(s.dropFirst().dropLast())
        }
        s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !s.contains(" ") || s.hasPrefix("/") || s.hasPrefix("~/") else { return nil }
        if s.hasPrefix("~/") { s = FileManager.default.homeDirectoryForCurrentUser.path + String(s.dropFirst()) }
        if s.hasPrefix("/") {
            return isFile(s) ? .file(URL(fileURLWithPath: s)) : nil
        }
        if let url = URL(string: s), ["http", "https"].contains(url.scheme ?? ""), platform(url) != nil {
            return .post(url)
        }
        return nil
    }

    /// Blocks split at blank lines; a list item also starts a block of its own kind.
    static func paragraphs(_ text: String) -> [[String]] {
        var out: [[String]] = []
        var cur: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !cur.isEmpty { out.append(cur); cur = [] }
            } else if let last = cur.last, (bullet(last) == nil) != (bullet(line) == nil) {
                out.append(cur); cur = [line]
            } else {
                cur.append(line)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// A reply's text as blocks to draw (2026-10-18): tables, headings, lists, code and quotes
    /// showed as raw markdown. Same rules as the markdown reader (MarkdownText).
    static func blocks(_ text: String) -> [ChatBlock] {
        let lines = text.components(separatedBy: "\n")
        var out: [ChatBlock] = []
        var para: [String] = []
        var items: [ChatListItem] = []
        func flush() {
            if !para.isEmpty { out.append(.text(para)); para = [] }
            if !items.isEmpty { out.append(.list(items)); items = [] }
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { flush(); i += 1; continue }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                var j = i + 1
                while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix(String(t.prefix(3))) { j += 1 }
                out.append(.code(lines[(i + 1)..<min(j, lines.count)].joined(separator: "\n")))
                i = j + 1; continue
            }
            let hashes = t.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), t.dropFirst(hashes).first == " " {
                flush()
                out.append(.heading(hashes, t.dropFirst(hashes).trimmingCharacters(in: .whitespaces)))
                i += 1; continue
            }
            if t.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
                flush(); out.append(.rule); i += 1; continue
            }
            if t.hasPrefix("|"), i + 1 < lines.count, MarkdownText.isTableSeparator(lines[i + 1]) {
                flush()
                var rows = [MarkdownText.tableCells(t)]
                var j = i + 2
                while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(MarkdownText.tableCells(lines[j].trimmingCharacters(in: .whitespaces))); j += 1
                }
                out.append(.table(rows))
                i = j; continue
            }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1
                }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if let item = MarkdownText.listItem(line) {
                if !para.isEmpty { out.append(.text(para)); para = [] }
                let numbered = item.mark.first?.isNumber == true
                items.append(ChatListItem(depth: item.depth, mark: numbered ? item.mark : nil, text: item.body))
                i += 1; continue
            }
            // A line under a list item, indented or not, belongs to that item.
            if !items.isEmpty {
                items[items.count - 1].text += " " + t
                i += 1; continue
            }
            para.append(line)
            i += 1
        }
        flush()
        return out
    }

    /// The text of a "- " or "* " list item, else nil.
    static func bullet(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        for p in ["- ", "* ", "• "] where t.hasPrefix(p) { return String(t.dropFirst(p.count)) }
        return nil
    }

    static func isFile(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && !dir.boolValue
    }

    /// "LinkedIn" or "X" for a post link, else nil.
    static func platform(_ url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        if host.hasSuffix("linkedin.com") { return "LinkedIn" }
        if host == "x.com" || host.hasSuffix(".x.com") || host.hasSuffix("twitter.com") { return "X" }
        return nil
    }

    /// The same post with or without a query, a trailing slash or www.
    static func key(_ s: String) -> String {
        var k = s.lowercased()
        if let q = k.firstIndex(of: "?") { k = String(k[..<q]) }
        while k.hasSuffix("/") { k.removeLast() }
        for p in ["https://", "http://", "www."] where k.hasPrefix(p) { k = String(k.dropFirst(p.count)) }
        return k.replacingOccurrences(of: "twitter.com", with: "x.com")
    }

    /// A post's text without its blank lines, for a short preview.
    static func compact(_ text: String) -> String {
        text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: "\n")
    }
}

/// Claude's reply: text with inline markdown, and a card for each reference line.
/// No AppModel here: every change to it redrew and reparsed every reply of the chat. The
/// panel around the replies opens their links (ChatReply.links).
struct ChatReply: View {
    @Environment(\.chatFrozen) private var frozen
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(ChatRefs.pieces(text).enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let t):
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(ChatRefs.blocks(t).enumerated()), id: \.offset) { i, block in
                            self.block(block).padding(.top, i > 0 ? Self.room(above: block) : 0)
                        }
                    }
                case .file(let url):
                    if frozen { Text(url.lastPathComponent).font(Theme.body) }
                    else { FileRefCard(url: url).padding(.vertical, 4) }
                case .post(let url):
                    if frozen { Text(url.lastPathComponent).font(Theme.body) }
                    else { PostRefCard(url: url).padding(.vertical, 4) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    @MainActor private static var linksCache: (ObjectIdentifier, OpenURLAction)?
    /// A markdown link to a file opens it in Takes, not in Finder. One action per app, made once:
    /// a new one on every redraw changed the environment of the whole transcript (2026-10-03).
    @MainActor static func links(_ app: AppModel) -> OpenURLAction {
        if let (id, action) = linksCache, id == ObjectIdentifier(app) { return action }
        let action = OpenURLAction { [weak app] url in
            guard let app else { return .systemAction }
            if url.isFileURL || url.scheme == "takes" { app.follow(url); return .handled }
            return .systemAction
        }
        linksCache = (ObjectIdentifier(app), action)
        return action
    }

    /// More room above a heading, or a bold line alone, which reads as one.
    private static func room(above block: ChatBlock) -> CGFloat {
        switch block {
        case .heading: return 10
        case .text(let l) where l.count == 1 && l[0].hasPrefix("**") && l[0].hasSuffix("**"): return 10
        default: return 0
        }
    }

    @ViewBuilder private func block(_ b: ChatBlock) -> some View {
        switch b {
        case .text(let lines):
            prose(lines.joined(separator: "\n"))
        case .heading(let level, let title):
            Text(Self.markdown(title)).font(Theme.sans(level <= 2 ? 15.5 : 14, .semibold)).foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .list(let items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.mark ?? "•").font(Theme.sans(13.5)).monospacedDigit().foregroundStyle(Theme.faint)
                            .frame(minWidth: items.contains { $0.mark != nil } ? 16 : 0, alignment: .trailing)
                        prose(item.text)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .table(let rows):
            ChatTable(rows: rows)
        case .code(let code):
            // Long lines wrap: a scroll view inside the scrolling transcript fights it.
            Text(code).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
        case .quote(let q):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1).fill(Theme.border).frame(width: 2)
                Text(Self.markdown(q)).font(Theme.sans(13.5)).foregroundStyle(Theme.muted)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle().fill(Theme.border).frame(height: 0.5).padding(.vertical, 4)
        }
    }

    private func prose(_ s: String) -> some View {
        Text(Self.markdown(s)).font(Theme.sans(13.5)).foregroundStyle(Theme.ink)
            .lineSpacing(4)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A streaming reply redraws 10 times a second; its earlier paragraphs do not change, so
    /// their parsed text comes from here.
    @MainActor private static var parsed: [String: AttributedString] = [:]

    @MainActor static func markdown(_ s: String) -> AttributedString {
        if let hit = parsed[s] { return hit }
        if parsed.count > 3000 { parsed.removeAll(keepingCapacity: true) }
        let a = parse(s)
        parsed[s] = a
        return a
    }

    private static func parse(_ s: String) -> AttributedString {
        // An absolute path as a link target becomes a file link.
        let fixed = s.replacingOccurrences(of: "](/", with: "](file:///")
        return (try? AttributedString(markdown: fixed, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

/// A markdown table in a reply: a header row, hairlines between rows, columns that share the
/// panel's width. A narrow column keeps its own width; the wide ones split the rest and wrap.
struct ChatTable: View {
    let rows: [[String]]

    var body: some View {
        let cols = rows.map(\.count).max() ?? 0
        ChatTableLayout(columns: cols) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                ForEach(0..<cols, id: \.self) { c in
                    Text(ChatReply.markdown(c < row.count ? row[c] : ""))
                        .font(Theme.sans(12.5, r == 0 ? .semibold : .regular))
                        .foregroundStyle(r == 0 ? Theme.muted : Theme.ink)
                        .lineSpacing(2)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(r == 0 ? Theme.hover : .clear)
                        .overlay(alignment: .bottom) {
                            if r < rows.count - 1 { Rectangle().fill(Theme.border).frame(height: 0.5) }
                        }
                }
            }
        }
        .textSelection(.enabled)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border, lineWidth: 0.5))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Cells in row order. Each column gets its natural width if all fit; if not, the narrow columns
/// keep theirs and the wide ones share what is left, so their text wraps.
struct ChatTableLayout: Layout {
    let columns: Int

    struct Plan { var widths: [CGFloat]; var heights: [CGFloat] }

    func plan(_ width: CGFloat?, _ cells: Subviews) -> Plan {
        guard columns > 0, !cells.isEmpty else { return Plan(widths: [], heights: []) }
        let rowCount = (cells.count + columns - 1) / columns
        var natural = Array(repeating: CGFloat(0), count: columns)
        for (i, cell) in cells.enumerated() {
            natural[i % columns] = max(natural[i % columns], ceil(cell.sizeThatFits(.unspecified).width))
        }
        var widths = natural
        if let width, natural.reduce(0, +) > width {
            // Fill the narrowest columns first; each takes its natural width or a fair share.
            var left = width
            for (n, c) in natural.indices.sorted(by: { natural[$0] < natural[$1] }).enumerated() {
                let share = max(left / CGFloat(columns - n), 40)
                widths[c] = min(natural[c], share)
                left -= widths[c]
            }
        }
        var heights = Array(repeating: CGFloat(0), count: rowCount)
        for (i, cell) in cells.enumerated() {
            let h = cell.sizeThatFits(ProposedViewSize(width: widths[i % columns], height: nil)).height
            heights[i / columns] = max(heights[i / columns], ceil(h))
        }
        return Plan(widths: widths, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let p = plan(proposal.width, subviews)
        return CGSize(width: p.widths.reduce(0, +), height: p.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = plan(bounds.width, subviews)
        var y = bounds.minY
        for r in p.heights.indices {
            var x = bounds.minX
            for c in 0..<columns {
                let i = r * columns + c
                guard i < subviews.count else { break }
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: p.widths[c], height: p.heights[r]))
                x += p.widths[c]
            }
            y += p.heights[r]
        }
    }
}

/// A card that lifts a little on hover.
private struct RefCard<Content: View>: View {
    let help: String
    @ViewBuilder let content: Content
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hover ? Theme.muted.opacity(0.35) : Theme.border, lineWidth: 0.5))
                .shadow(color: .black.opacity(hover ? 0.08 : 0), radius: 8, y: 3)
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Theme.motion, value: hover)
        .help(help)
    }
}

/// The look of a RefCard around content that is not one button: a frame or a player inside.
private struct CardShell: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hover ? Theme.muted.opacity(0.35) : Theme.border, lineWidth: 0.5))
            .shadow(color: .black.opacity(hover ? 0.08 : 0), radius: 8, y: 3)
            .onHover { hover = $0 }
            .animation(Theme.motion, value: hover)
    }
}

/// A file from a session: its frame (video, image) or its text (a post file).
///
/// The card has its final size from the start: a picture that loads later fills the space kept
/// for it. The disk is read once per file, not on every redraw while a reply streams in.
struct FileRefCard: View {
    @Environment(AppModel.self) var app
    let url: URL
    private let asset: Asset
    private let session: String?
    @State private var image: NSImage?
    @State private var duration: Double?
    @State private var postText: String?
    /// The video plays in the card, with sound and controls (2026-10-03).
    @State private var playing = false
    @ObservedObject private var chatAudio = ChatAudio.shared

    init(url: URL) {
        self.url = url
        let found = Self.look(url)
        asset = found.asset
        session = found.session
        _image = State(initialValue: Thumbs.shared.cached(found.asset))
    }

    /// Recent lookups. A streaming reply redraws the card many times a second; a few seconds
    /// later the file is read again, so a file changed in place shows its new frame.
    @MainActor private static var known: [URL: (asset: Asset, session: String?, at: Date)] = [:]

    @MainActor private static func look(_ url: URL) -> (asset: Asset, session: String?) {
        if let k = known[url], Date().timeIntervalSince(k.at) < 3 { return (k.asset, k.session) }
        let asset = Asset.at(url)
        // The session folder above the file, for its title.
        var session: String?
        var dir = url.deletingLastPathComponent()
        while dir.pathComponents.count > 2 {
            if let meta = Store.readMeta(dir) { session = meta.title; break }
            dir = dir.deletingLastPathComponent()
        }
        known[url] = (asset, session, Date())
        return (asset, session)
    }

    private var postPlatform: PostPlatform? {
        PostPlatform.allCases.first { url.path.hasSuffix("/" + $0.rel) }
    }

    var body: some View {
        Group {
            if visual { mediaCard } else if asset.kind == .audio, postPlatform == nil { audioCard } else { refCard }
        }
        // A vertical or square frame makes a narrow card; a wide one takes the chat's width.
        .frame(maxWidth: visual && ratio < 1.2 ? (ratio < 0.9 ? 210 : 280) : .infinity)
        .takesContextMenu { [app] in menu(app) }  // the rows run outside body
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: url) {
            if let p = postPlatform {
                postText = PostFile.read(url.deletingLastPathComponent().deletingLastPathComponent(), p)
                    .map { ChatRefs.compact($0.text) }
                return
            }
            let a = asset
            image = Thumbs.shared.cached(a)
            if image == nil {
                image = a.kind == .video ? await Thumbs.shared.frame(waitingFor: url) : await Thumbs.shared.image(a)
            }
            if a.kind == .video || a.kind == .audio { duration = await Thumbs.shared.duration(Asset.at(url)) }
        }
    }

    private var visual: Bool { asset.kind == .video || asset.kind == .image }

    /// The card's right-click rows, for the card's own file, in the order of the Assets tab (2026-12-22).
    /// No Trash here: the reply still names the file.
    @MenuBuilder private func menu(_ app: AppModel) -> [MenuItem] {
        let home = AppModel.session(containing: url)
        if home != nil {
            MenuButton("Open in Takes", icon: "play.rectangle") { app.follow(url) }
        }
        // The ask goes in the chat box, so only for a file of the session on screen.
        if let home, home == app.library.current?.url.standardizedFileURL, app.board == nil,
           asset.kind == .video || asset.kind == .audio, Plugins.isInstalled("voices") {
            let rel = String(url.standardizedFileURL.path.dropFirst(home.path.count + 1))
            MenuButton("Fix Words…", icon: "text.badge.checkmark") { app.chats.chat(home).draft = ElevenLabs.fixDraft(rel) }
            MenuButton("Change Voice…", icon: "waveform") { app.chats.chat(home).draft = ElevenLabs.voiceDraft(rel) }
        }
        FileRows.all(url)
    }

    /// In Takes when the file is in a session; else (a file dropped into the chat) in its own app.
    private func open() {
        if AppModel.session(containing: url) == nil { NSWorkspace.shared.openSoon(url); return }
        app.follow(url)
    }

    /// A frame or a video: the video plays right here in the glass player; the name below opens
    /// the file in Takes. Not one big button, so a click on the video never bounces the card.
    private var mediaCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The frame in its own format: no dark bars beside a vertical video (2026-10-03).
            Theme.stage
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if playing {
                        GlassPlayer(url: url, onOpen: open)
                    } else {
                        ZStack {
                            if let image { Image(nsImage: image).resizable().scaledToFill() }
                            if asset.kind == .video {
                                Button { playing = true } label: { GlassPlayButton(size: 52) }
                                    .buttonStyle(PressScale())
                                    .help("Play here, with sound")
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if asset.kind == .video { playing = true } else { open() } }
                    }
                }
                .clipped()
            Button(action: open) {
                caption.padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(url.lastPathComponent) in Takes")
        }
        .modifier(CardShell())
    }

    /// A sound: it plays right here (2026-10-06). A click on the card plays or stops it; the
    /// arrow opens the file in Takes.
    private var audioCard: some View {
        let on = chatAudio.url == url
        return Button { chatAudio.toggle(url) } label: {
            HStack(spacing: 10) {
                Image(systemName: on && chatAudio.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13)).foregroundStyle(on ? Theme.accentInk : Theme.muted)
                    .frame(width: 34, height: 34)
                    .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text((url.lastPathComponent as NSString).deletingPathExtension)
                            .font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        if let session { Text(session).font(Theme.sans(11)).foregroundStyle(Theme.faint).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    Text(on && chatAudio.playing ? SessionDoc.clock(chatAudio.time) : duration.map(SessionDoc.clock) ?? url.pathExtension.uppercased())
                        .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).monospacedDigit().fixedSize()
                }
                Button(action: open) {
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.faint).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(url.lastPathComponent) in Takes")
            }
            .padding(10)
            .overlay(alignment: .bottomLeading) {
                if on, chatAudio.length > 0 {
                    GeometryReader { g in
                        Theme.accent.frame(width: g.size.width * min(1, chatAudio.time / chatAudio.length), height: 2)
                    }
                    .frame(height: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on && chatAudio.playing ? "Stop" : "Play here")
        .modifier(CardShell())
    }

    private var refCard: some View {
        RefCard(help: "Open \(url.lastPathComponent) in Takes") {
            if let postPlatform {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        PlatformLogo(platform: postPlatform.name, size: 14)
                        Text("\(postPlatform.name) post").font(Theme.sans(12, .semibold))
                        if let session { Text("· \(session)").font(Theme.sans(12)).foregroundStyle(Theme.faint).lineLimit(1) }
                    }
                    if let postText {
                        Text(postText).font(Theme.sans(12.5)).foregroundStyle(Theme.muted).lineLimit(4)
                    }
                }
                .padding(12)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Theme.muted)
                        .frame(width: 34, height: 34)
                        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
                    caption
                }
                .padding(10)
            }
        } action: { open() }
    }


    /// Width over height: the frame's, else a guess from the name ("(V)" is a vertical clip).
    private var ratio: CGFloat {
        if let image, image.size.height > 0 { return min(max(image.size.width / image.size.height, 0.5), 2.2) }
        let name = url.lastPathComponent
        if name.contains("(V)") || name.contains("vertical") { return 9.0 / 16.0 }
        return 16.0 / 9.0
    }

    private var caption: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text((url.lastPathComponent as NSString).deletingPathExtension)
                    .font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.ink)
                    .lineLimit(1).truncationMode(.middle)
                if let session { Text(session).font(Theme.sans(11)).foregroundStyle(Theme.faint).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Text(duration.map(SessionDoc.clock) ?? url.pathExtension.uppercased())
                .font(Theme.mono(11.5)).foregroundStyle(Theme.faint).fixedSize()
        }
    }

    private var icon: String {
        switch asset.kind {
        case .video: return "film"
        case .image: return "photo"
        case .audio: return "waveform"
        case .other: return "doc"
        }
    }
}

/// The one sound that plays from the chat. A new one stops the last.
@MainActor
final class ChatAudio: ObservableObject {
    static let shared = ChatAudio()
    @Published private(set) var url: URL?
    @Published private(set) var playing = false
    @Published private(set) var time: Double = 0
    @Published private(set) var length: Double = 0
    private var audio: AVAudioPlayer?
    private var watch: Timer?

    func toggle(_ file: URL) {
        if url == file, let audio {
            if audio.isPlaying { audio.pause(); playing = false; watch?.invalidate() } else { play() }
            return
        }
        stop()
        audio = try? AVAudioPlayer(contentsOf: file)
        guard let audio else { url = nil; return }
        url = file
        length = audio.duration
        play()
    }

    private func play() {
        guard let audio else { return }
        if audio.currentTime >= audio.duration - 0.01 { audio.currentTime = 0 }
        audio.play()
        playing = true
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let a = self.audio else { return }
                self.time = a.currentTime
                if !a.isPlaying { self.playing = false; self.time = 0; self.url = nil; self.watch?.invalidate() }
            }
        }
    }

    func stop() {
        audio?.stop(); audio = nil
        watch?.invalidate(); watch = nil
        playing = false; time = 0; url = nil
    }
}

/// A published post: its text and numbers when Takes or the dashboard knows it.
struct PostRefCard: View {
    @Environment(AppModel.self) var app
    let url: URL
    @State private var found: Found?

    struct Found: Equatable {
        var title: String
        var detail: String?
        var session: URL?
        var reach: Int?
        var engagements: Int?
        var rate: Double?
    }

    private var platform: String { ChatRefs.platform(url) ?? "Post" }

    var body: some View {
        RefCard(help: "Open the post on \(platform)") {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    PlatformLogo(platform: platform, size: 14)
                    Text(found?.title ?? "\(platform) post").font(Theme.sans(12.5, .semibold))
                        .foregroundStyle(Theme.ink).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                if let d = found?.detail {
                    Text(d).font(Theme.sans(12.5)).foregroundStyle(Theme.muted).lineLimit(3)
                }
                if let f = found, f.reach != nil || f.engagements != nil {
                    HStack(spacing: 14) {
                        if let r = f.reach { stat(r.formatted(), platform == "X" ? "views" : "impressions") }
                        if let e = f.engagements { stat(e.formatted(), "engagements") }
                        if let r = f.rate { stat(String(format: "%.1f%%", r), "rate") }
                    }
                } else if found == nil {
                    Text(url.absoluteString).font(Theme.mono(11)).foregroundStyle(Theme.faint)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let s = found?.session {
                    Button("Open in Takes") {
                        let p = PostPlatform.allCases.first { $0.name == platform } ?? .linkedin
                        app.follow(s.appending(path: p.rel))
                    }
                    .buttonStyle(.plain).font(Theme.sans(11.5, .medium)).foregroundStyle(Theme.accentInk)
                }
            }
            .padding(12)
        } action: {
            NSWorkspace.shared.openSoon(url)
        }
        .task(id: url) { found = lookup() }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
            Text(label).font(Theme.sans(11)).foregroundStyle(Theme.faint)
        }
    }

    /// A session's post first (its text and latest numbers), then the dashboard's lists.
    private func lookup() -> Found? {
        let k = ChatRefs.key(url.absoluteString)
        let root = app.library.root
        if app.performance.items.isEmpty { app.performance.scan(root, grouped: app.library.grouped) }
        if let item = app.performance.items.first(where: { $0.post.url.map(ChatRefs.key) == k }) {
            let p = PostPlatform.allCases.first { $0.name == item.post.platform } ?? .linkedin
            let text = PostFile.read(item.session, p).map { ChatRefs.compact($0.text) }
            let s = item.post.latest
            let eng = s?.engagement
            let rate = s.flatMap { st in st.reach.flatMap { $0 > 0 ? Double(eng ?? 0) / Double($0) * 100 : nil } }
            return Found(title: item.title, detail: text, session: item.session,
                         reach: s?.reach, engagements: eng, rate: rate)
        }
        if let social = app.performance.social ?? SocialData.read(root) {
            let all = social.recent + social.top_linkedin + social.top_x + social.patterns.values.flatMap(\.top)
            if let e = all.first(where: { ChatRefs.key($0.url) == k }) {
                let day = (try? Date(e.date, strategy: .iso8601.year().month().day()))?
                    .formatted(.dateTime.month(.abbreviated).day().year()) ?? e.date
                return Found(title: e.title, detail: day, reach: e.reach, engagements: e.engagements, rate: e.rate)
            }
        }
        return nil
    }
}
