import AVFoundation
import SwiftUI

/// Home only links times when a reply identifies one playable video (2026-12-21).
struct StartMoment: Equatable, Identifiable {
    let id: Int
    let title: String

    init?(line: String) {
        let fields = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2, let time = Self.seconds(fields[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        id = time
        title = fields[1].trimmingCharacters(in: .whitespaces)
        if title.isEmpty { return nil }
    }

    static func seconds(_ stamp: String) -> Int? {
        guard let match = stamp.wholeMatch(of: #/([0-9]{1,3}):([0-5][0-9])/#),
              let m = Int(match.1), let s = Int(match.2) else { return nil }
        return m * 60 + s
    }

    /// Keep links and code spans in the agent's Markdown intact.
    static func links(_ text: String) -> String {
        text.replacing(#/`[^`\n]*`|\[[^\]\n]*\]\([^\n)]*\)|(^|[^\w:/])([0-9]{1,3}:[0-5][0-9])(?![\w:])/#) { match in
            guard let prefix = match.1, let stamp = match.2, let time = seconds(String(stamp)) else { return String(match.0) }
            return "\(prefix)[\(stamp)](takes-moment://seek/\(time))"
        }
    }
}

struct StartClip: Equatable {
    let session: URL
    let file: URL
    let title: String
    let label: String
    let scenes: [StartMoment]

    /// A named file wins over the latest cut. Never auto-load an arbitrary path from an answer.
    static func resolve(_ text: String, sessions: Set<URL>) -> Self? {
        let parts = StartAnswer.split(text)
        guard parts.cards.count == 1, let path = parts.cards[0].session?.standardizedFileURL,
              let session = StartVideos.session(at: path), sessions.contains(session),
              let file = path == session ? StartVideos.picture(of: session)?.standardizedFileURL : path,
              Asset.kind(of: file) == .video, FileManager.default.fileExists(atPath: file.path),
              AppModel.inside(file, session) else { return nil }
        var seen = Set<Int>()
        let scenes = parts.scenes.filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
        return Self(session: session, file: file, title: Store.readMeta(session)?.title ?? session.lastPathComponent,
                    label: parts.cards[0].label, scenes: scenes)
    }
}

/// Separate from the app's selected session. Closing the preview never leaves Home.
@MainActor @Observable final class StartPreview {
    var clip: StartClip?
    var collapsed = false
    var expanded = false
    var position = 0.0
    var seekID = 0

    func show(_ next: StartClip?) {
        if clip?.file != next?.file { collapsed = false; expanded = false; position = 0 }
        clip = next
    }

    func seek(_ seconds: Int) {
        position = Double(seconds)
        seekID += 1
        collapsed = false
        expanded = true
    }
}

struct StartPreviewStrip: View {
    let clip: StartClip
    let preview: StartPreview
    var body: some View {
        Button { preview.expanded = true; preview.collapsed = false } label: {
            HStack(spacing: 12) {
                StartPicture(video: clip.file).frame(width: 60, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
                Text(clip.title).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                Label("Show video", systemImage: "play.rectangle").font(Theme.sans(12, .medium)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.surface).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct StartVideoPane: View {
    let clip: StartClip
    let preview: StartPreview
    @Environment(AppModel.self) private var app: AppModel?
    @StateObject private var clock: PlayerClock

    init(clip: StartClip, preview: StartPreview) {
        self.clip = clip
        self.preview = preview
        _clock = StateObject(wrappedValue: PlayerClock(url: clip.file))
    }

    var body: some View {
        let ratio = clock.size.height > 0 && clock.size.width > 0 ? clock.size.width / clock.size.height : 16.0 / 9
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(clip.title).font(Theme.display(18)).foregroundStyle(Theme.ink).lineLimit(2)
                        Text([clip.label, clock.duration > 0 ? SessionDoc.clock(clock.duration) : ""].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                            .font(Theme.sans(12)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer()
                    Button { preview.collapsed = true; preview.expanded = false } label: {
                        Image(systemName: "xmark").frame(width: 28, height: 28).contentShape(Rectangle())
                    }.buttonStyle(PressStyle()).foregroundStyle(Theme.muted).help("Hide video")
                }
                GlassPlayer(url: clip.file, autoplay: false, clock: clock, onOpen: { app?.open(clip.file, at: clock.time) })
                    .aspectRatio(ratio, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onChange(of: clock.duration > 0, initial: true) { _, ready in if ready { clock.seek(preview.position) } }
                    .onChange(of: preview.seekID) { _, _ in if clock.duration > 0 { clock.seek(preview.position) } }
                let scenes = clip.scenes.filter { Double($0.id) < clock.duration }
                if !scenes.isEmpty {
                    Text("In this cut").font(Theme.sans(12, .medium)).foregroundStyle(Theme.muted)
                    StartSceneList(head: clock.head, video: clip.file, scenes: scenes, duration: clock.duration, seek: clock.seek)
                }
            }
            .padding(20)
        }
        .background(Theme.surface)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 1) }
        .onDisappear { if preview.clip?.file == clip.file { preview.position = clock.time } }
    }
}

/// Only the selection follows the playhead, not the transcript or the field.
private struct StartSceneList: View {
    @ObservedObject var head: Playhead
    let video: URL
    let scenes: [StartMoment]
    let duration: Double
    let seek: (Double) -> Void

    var body: some View {
        LazyVStack(spacing: 3) {
            ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                let start = Double(scene.id)
                let end = index + 1 < scenes.count ? Double(scenes[index + 1].id) : duration
                let active = head.time >= start && (head.time < end || end == duration)
                Button { seek(start) } label: {
                    HStack(spacing: 11) {
                        StartSceneFrame(video: video, seconds: start)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(scene.title).font(Theme.sans(12.5, .medium)).foregroundStyle(active ? Theme.accentInk : Theme.ink).lineLimit(2)
                            Text("\(SessionDoc.clock(start)) – \(SessionDoc.clock(end))").monospacedDigit().font(Theme.sans(11.5)).foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(active ? Theme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

private struct StartSceneFrame: View {
    let video: URL
    let seconds: Double
    @State private var image: NSImage?
    var body: some View {
        Theme.paper.overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
            .frame(width: 68, height: 39).clipShape(RoundedRectangle(cornerRadius: 6))
            .task {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 200, height: 200)
                gen.requestedTimeToleranceBefore = .zero
                if let (frame, _) = try? await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)), !Task.isCancelled {
                    image = NSImage(cgImage: frame, size: .zero)
                }
            }
    }
}
