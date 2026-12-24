import SwiftUI

// What a chat shows beside plain bubbles (2026-12-22, as on the Mac): replies with headings, lists
// and tables, the files you sent, the renders that run, and the way on after a cut-off reply.

/// Takes's reply, block by block. A file on a line of its own is its picture.
struct ReplyView: View {
    let text: String
    let files: [RemoteFile]
    let show: (RemoteFile) -> Void

    private final class Parsed { let blocks: [ReplyBlock]; init(_ b: [ReplyBlock]) { blocks = b } }
    nonisolated(unsafe) private static let cache: NSCache<NSString, Parsed> = { let c = NSCache<NSString, Parsed>(); c.countLimit = 600; return c }()

    static func blocks(_ text: String) -> [ReplyBlock] {
        if let hit = cache.object(forKey: text as NSString) { return hit.blocks }
        let b = ReplyBlocks.parse(text)
        cache.setObject(Parsed(b), forKey: text as NSString)
        return b
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { i, b in
                block(b).padding(.top, i > 0 && Self.isHeading(b) ? 6 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func isHeading(_ b: ReplyBlock) -> Bool { if case .heading = b { true } else { false } }

    @ViewBuilder private func block(_ b: ReplyBlock) -> some View {
        switch b {
        case .text(let t): prose(t)
        case .heading(let level, let t):
            Text(Bubble.markdown(t)).font(.inter(level <= 2 ? .headline : .body, .semibold)).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        case .list(let items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(item.mark ?? "•").monospacedDigit().foregroundStyle(Palette.muted)
                            .frame(minWidth: item.mark == nil ? 8 : 20, alignment: .trailing)
                        prose(item.text)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                    .accessibilityElement(children: .combine)
                }
            }
        case .table(let rows): ReplyTable(rows: rows)
        case .code(let code):
            // Long lines wrap: a sideways scroll inside the chat fights with it.
            Text(code).font(.footnote.monospaced()).foregroundStyle(Palette.ink).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .quote(let q):
            Text(Bubble.markdown(q)).foregroundStyle(Palette.muted).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 13)
                .overlay(alignment: .leading) { Capsule().fill(Palette.border).frame(width: 3) }
        case .rule:
            Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 2)
        case .file(let path):
            FileCard(file: files.first { $0.path == path } ?? Bubble.guess(path), show: show)
        }
    }

    private func prose(_ t: String) -> some View {
        Text(Bubble.markdown(t)).foregroundStyle(Palette.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A table that fits the phone: columns share the width, words wrap, the first row is the header.
/// From four columns on it scrolls sideways: narrower columns broke every word.
private struct ReplyTable: View {
    let rows: [[String]]

    var body: some View {
        let wide = (rows.first?.count ?? 0) > 3
        Group {
            if wide { ScrollView(.horizontal, showsIndicators: false) { grid(cell: 128) } } else { grid(cell: nil) }
        }
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
    }

    private func grid(cell: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                if r > 0 { Rectangle().fill(Palette.border).frame(height: 0.5) }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, text in
                        Text(Bubble.markdown(text)).font(.inter(.footnote, r == 0 ? .semibold : .regular))
                            .foregroundStyle(r == 0 ? Palette.muted : Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: cell ?? .infinity, alignment: .leading)
                            .frame(width: cell, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A picture, video or other file you sent, small under your words.
struct SentFile: View {
    @EnvironmentObject var model: Model
    let file: RemoteFile
    let show: (RemoteFile) -> Void

    var body: some View {
        Button { show(file) } label: {
            if file.isVideo || file.isImage {
                RemoteImage(url: model.api.thumb(file.path, width: 480), maxPixels: 480) { $0.resizable().scaledToFill() } placeholder: { Palette.well }
                    .frame(width: 150, height: 150)
                    .overlay {
                        if file.isVideo {
                            Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.accent)
                                .frame(width: 38, height: 38).background(.white, in: Circle())
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
            } else {
                Label(file.name, systemImage: file.isAudio ? "waveform" : "doc").font(.inter(.footnote, .medium)).lineLimit(1)
                    .foregroundStyle(Palette.ink).padding(.horizontal, 14).frame(height: 40)
                    .background(Palette.accentSoft, in: Capsule())
            }
        }
        .buttonStyle(.press)
        .accessibilityLabel("Open \(file.name)")
    }
}

// MARK: - Renders and other long jobs

/// What runs now, over the message box: "Is my render done?" had no answer on the phone (2026-12-22).
struct JobsRow: View {
    @EnvironmentObject var model: Model
    let sessionID: String
    let jobs: [Job]
    /// Stop asks once more, in place.
    @State private var stopping: String?

    var body: some View {
        VStack(spacing: 6) {
            ForEach(jobs.prefix(3)) { row($0) }
            if jobs.count > 3 {
                Text("+\(jobs.count - 3) more").font(.inter(.footnote)).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
            }
        }
        .animation(Brand.quick, value: jobs)
        .animation(Brand.quick, value: stopping)
    }

    private func row(_ j: Job) -> some View {
        HStack(spacing: 10) {
            Image(systemName: j.failed ? "exclamationmark.triangle" : j.icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(j.failed ? Palette.warn : Palette.accentInk).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                if !j.failed { Text(j.label).font(.inter(.footnote, .semibold)).foregroundStyle(Palette.ink).lineLimit(1) }
                Text(j.line).font(.inter(.footnote)).monospacedDigit().foregroundStyle(j.failed ? Palette.ink : Palette.muted)
                    .lineLimit(j.failed ? 3 : 1).contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            if j.failed {
                Button("Ask Takes") { act(j, "ask") }.buttonStyle(.pill(.soft, small: true))
                Button { act(j, "dismiss") } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                        .frame(width: 32, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.press).accessibilityLabel("Close")
            } else if j.stoppable {
                Button(stopping == j.id ? "Stop it" : "Stop") {
                    if stopping == j.id { stopping = nil; act(j, "stop") } else {
                        stopping = j.id
                        Task { try? await Task.sleep(for: .seconds(3)); if stopping == j.id { stopping = nil } }
                    }
                }
                .buttonStyle(.pill(stopping == j.id ? .record : .quiet, small: true))
                .accessibilityLabel(stopping == j.id ? "Stop \(j.label) now" : "Stop \(j.label)")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 7)
        .background(alignment: .bottomLeading) {
            if let p = j.progress {
                GeometryReader { g in Rectangle().fill(Palette.accent).frame(width: g.size.width * p, height: 3).frame(maxHeight: .infinity, alignment: .bottom) }
                    .animation(Brand.spring, value: p)
            }
        }
        .background(Palette.paper)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("job-row")
    }

    private func act(_ j: Job, _ action: String) {
        Task { do { try await model.api.job(sessionID, j.id, action) } catch { model.error = error.localizedDescription; model.toast = error.localizedDescription } }
    }
}

/// Files: the videos that will be there, with how far each is.
struct OnTheWay: View {
    let jobs: [Job]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On the way").font(.nunito(size: 18, relativeTo: .headline)).foregroundStyle(Palette.ink)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) { ForEach(jobs) { tile($0) } }
        }
        .accessibilityIdentifier("on-the-way")
    }

    private func tile(_ j: Job) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                LinearGradient(colors: [Palette.accent, Palette.accentInk], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let p = j.progress {
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 5)
                        Circle().trim(from: 0, to: p).stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                        Text("\(Int((p * 100).rounded()))").font(.inter(.callout, .bold)).monospacedDigit().foregroundStyle(.white)
                            .contentTransition(.numericText())
                    }
                    .frame(width: 58, height: 58)
                    .animation(Brand.spring, value: p)
                } else { WorkingDots(color: .white) }
            }
            .frame(height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(j.title ?? j.label).font(.inter(.footnote, .medium)).lineLimit(1).foregroundStyle(Palette.ink)
            Text(j.line).font(.inter(.caption)).monospacedDigit().lineLimit(2).foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Over the message box

/// After a quit in the middle of a reply, or while the Mac is offline: the Mac's two lines.
struct RunNote: View {
    @EnvironmentObject var model: Model
    let id: String
    let chat: Chat

    var body: some View {
        if chat.cutOff == true, !chat.running {
            Button {
                Task { do { try await model.api.goOn(id) } catch { model.toast = error.localizedDescription } }
            } label: { Label("Continue where Takes stopped", systemImage: "arrow.clockwise") }
                .buttonStyle(.pill(.soft, small: true))
                .transition(.opacity)
        } else if chat.reconnecting == true {
            HStack(spacing: 8) {
                WorkingDots(color: Palette.muted)
                Text("The Mac is offline. Takes goes on when it is back.").font(.inter(.footnote)).foregroundStyle(Palette.muted)
            }
            .transition(.opacity)
        }
    }
}

/// The words so far, while you talk: before, they came only after Stop.
struct VoiceWords: View {
    let voice: VoiceNote

    var body: some View {
        if voice.recording, !voice.transcript.isEmpty {
            Text(voice.transcript).font(.inter(.callout)).foregroundStyle(Palette.ink)
                .lineLimit(3).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
                .transition(.opacity.combined(with: .offset(y: 6)))
                .accessibilityHidden(true)
        }
    }
}
