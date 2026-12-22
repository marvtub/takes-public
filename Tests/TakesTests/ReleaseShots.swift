import AppKit
import AVFoundation
import ObjectiveC
import SwiftUI
import Testing
@testable import Takes

// Pictures for the release notes (2026-10-24): each change people can see gets a still or a short
// film, drawn from the real views on the public copy, with made-up data (never the user's library).
// They go on the GitHub release and are kept for marketing in scripts/public/docs/releases/<tag>/.
//   scripts/public/release-media.sh        # exports the public copy, runs this suite, makes the files
// Each release, replace `thisRelease` with the scenes of its changes: `still` for a view, `film`
// for motion (a page that changes, a list that fills). release-media.sh turns every film into an
// .mp4 (marketing) and an animated .webp (the notes).
let releaseMediaDir = ProcessInfo.processInfo.environment["TAKES_RELEASE_MEDIA"]

@MainActor @Suite(.serialized) struct ReleaseShots {
    var out: URL { URL(fileURLWithPath: releaseMediaDir!) }
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")

    /// The app's look in every picture: its fonts, its icon, Graphite.
    static func setUp() {
        _ = NSApplication.shared
        for f in (try? FileManager.default.contentsOfDirectory(at: repo.appending(path: "assets/fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        NSApp.applicationIconImage = NSImage(contentsOf: repo.appending(path: "assets/Takes.icns"))
        Look.shared.palette = .graphite
    }

    /// One picture of a view, as `<name>.png`. Use it for a change that does not move.
    func still(_ name: String, _ view: some View, size: CGSize, dark: Bool = true, wait: Double = 1.5) async {
        await ReadmeShots().shoot(name, view.foregroundStyle(Theme.ink).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.canvas), dark: dark, wait: wait, size: size, dir: out.path)
    }

    /// A short film of a view at the app's real speed, as numbered frames in `<name>.film/` with
    /// their times (ffconcat). `beats` change the state at a second of the film: a click, a page.
    /// Drawing a frame off screen takes about 130 ms, so the motion runs `slow` times slower while
    /// it films, and each frame keeps its time in the app.
    func film(_ name: String, _ view: some View, size: CGSize, seconds: Double, dark: Bool = true,
              beats: [(at: Double, run: () -> Void)] = [], slow: Double = 6) async throws {
        let dir = out.appending(path: "\(name).film")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Theme.pace = slow
        Onboarding.pace = slow
        defer { Theme.pace = 1; Onboarding.pace = 1 }
        // Top-aligned: a view that grows or shrinks (a page with more rows) stays in place.
        let host = NSHostingView(rootView: AnyView(view.foregroundStyle(Theme.ink)
            .frame(width: size.width, height: size.height, alignment: .top).background(Theme.canvas)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        var todo = beats.sorted { $0.at < $1.at }
        var times = "ffconcat version 1.0\n"
        var last: (String, Double)?
        var i = 0
        let start = Date()
        while true {
            let t = Date().timeIntervalSince(start) / slow
            if t > seconds { break }
            while let b = todo.first, b.at <= t { todo.removeFirst(); b.run() }
            try? await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = String(format: "%04d.png", i)
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: file))
            let now = Date().timeIntervalSince(start) / slow
            if let last { times += "file \(last.0)\nduration \(String(format: "%.3f", now - last.1))\n" }
            last = (file, now)
            i += 1
        }
        if let last { times += "file \(last.0)\nduration 0.5\nfile \(last.0)\n" }
        try times.write(to: dir.appending(path: "times.txt"), atomically: true, encoding: .utf8)
    }

    // The automatic draft uses only these public, synthetic scenes, not the changing release film.
    @Test(.enabled(if: releaseMediaDir != nil && ProcessInfo.processInfo.environment["TAKES_RELEASE_AREAS"] != nil))
    func automaticRelease() async throws {
        Self.setUp()
        defer { Look.shared.reset() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "automatic-release-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let suite = "automatic-release-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = arguments
        isolated[Plugins.removedKey] = Plugins.available.map(\.id).joined(separator: ",")
        UserDefaults.standard.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        let app = AppModel(library: Library(root: root), recordingDefaults: defaults)
        let areas = Set((ProcessInfo.processInfo.environment["TAKES_RELEASE_AREAS"] ?? "").split(separator: ","))
        if areas.contains("Welcome") {
            let resources = root.appending(path: "Resources")
            try fm.createDirectory(at: resources.appending(path: "Brand"), withIntermediateDirectories: true)
            try fm.copyItem(at: Self.repo.appending(path: "assets/brand/mascot.png"), to: resources.appending(path: "Brand/mascot.png"))
            ReleaseBundle.use(resources)
            defer { ReleaseBundle.use(nil) }
            let welcome = Onboarding.shared
            welcome.media = Self.repo.appending(path: "assets/onboarding")
            welcome.mascot = try #require(NSImage(contentsOf: Self.repo.appending(path: "assets/brand/mascot-512.png")))
            welcome.show()
            await OnboardingShots().shoot("welcome", OnboardingLayer().environment(app).font(Theme.body)
                .tint(Theme.accent).background(Theme.canvas), dark: false,
                size: CGSize(width: 1010, height: 618), directory: out)
            welcome.shown = false
        }
        if areas.contains("Recording") {
            isolated["notchLines"] = 3
            UserDefaults.standard.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
            app.followVoice = true
            app.shot = StoryShot(say: PrompterShots.script)
            app.voice.source = { PrompterShots.script }
            app.voice.jump(to: 14)
            let previousLevel = NotchVoiceLight.testLevel
            defer { NotchVoiceLight.testLevel = previousLevel }
            let layout = NotchLayout.make(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleTop: 950,
                                          notch: CGSize(width: 185, height: 32), body: NotchPanel.body(lines: 3))
            let size = NotchView.window(for: layout, floating: false)
            // AppKit captures the script but drops blur. Render the voice light on its own.
            NotchVoiceLight.testLevel = 0.43
            let renderer = ImageRenderer(content: NotchVoiceLight(reduceMotion: false, width: layout.frame.width)
                .environment(app).frame(width: layout.frame.width, height: layout.frame.height)
                .clipShape(NotchShape(necked: true)))
            renderer.scale = 2
            let light = try #require(renderer.nsImage)
            NotchVoiceLight.testLevel = nil
            let panel = NotchView(layout: layout, reduceMotionOverride: true, close: {}).environment(app)
                .overlay(alignment: .top) { Image(nsImage: light).padding(.top, layout.neck).blendMode(.screen) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(LinearGradient(colors: [Color(red: 0.06, green: 0.16, blue: 0.34),
                                                   Color(red: 0.17, green: 0.37, blue: 0.77)],
                                           startPoint: .top, endPoint: .bottom))
            await still("recording", panel, size: CGSize(width: size.width + 90, height: size.height + 30))
        }
        if areas.contains("Plugins") {
            defaults.set(Plugins.available.first?.id ?? "", forKey: Plugins.pickedKey)
            await still("plugins", PluginsBoard().environment(app).defaultAppStorage(defaults).tint(Theme.accent),
                        size: CGSize(width: 1100, height: 640))
        }
    }

    // MARK: This release

    @Test(.enabled(if: releaseMediaDir != nil)) func thisRelease() async throws {
        Self.setUp()
        defer { Look.shared.reset() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "release-shots-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let mascot = try #require(NSImage(contentsOf: Self.repo.appending(path: "assets/brand/mascot-512.png")))
        // The app's own pictures (the mascot) come from its bundle, which a test run does not have:
        // point the test runner's resources at the repo's brand files for these scenes.
        let resources = root.appending(path: "Resources")
        try fm.createDirectory(at: resources.appending(path: "Brand"), withIntermediateDirectories: true)
        try fm.copyItem(at: Self.repo.appending(path: "assets/brand/mascot.png"), to: resources.appending(path: "Brand/mascot.png"))
        ReleaseBundle.use(resources)
        defer { ReleaseBundle.use(nil) }

        // A made-up session to open: Maya's launch video.
        let session = root.appending(path: "Launches/2026-11-10-launch-video")
        try fm.createDirectory(at: session, withIntermediateDirectories: true)
        try Data(#"{"title":"Launch video","createdAt":"2026-11-10T10:00:00Z","named":true,"takes":[]}"#.utf8)
            .write(to: session.appending(path: "session.json"))
        let app = AppModel()
        app.library.setRoot(root)
        app.library.select(session)

        // The public welcome, before a visitor has sent anything or connected an agent.
        let welcome = Onboarding.shared
        welcome.media = Self.repo.appending(path: "assets/onboarding")
        welcome.mascot = mascot
        welcome.show()
        // Use the rotated poster. ReadmeShots would paint a square video frame over the controls.
        await OnboardingShots().shoot("just-ask", OnboardingLayer().environment(app).font(Theme.body)
            .tint(Theme.accent).background(Theme.canvas), dark: false,
            size: CGSize(width: 1010, height: 618), directory: out)
        welcome.shown = false

        let suite = "release-shots-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let camp = Basecamp(root: root, defaults: defaults)
        camp.commit(3, .week)
        // Mute the reward sounds only in the test process.
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var muted = arguments
        muted[CampAssets.soundKey] = false
        UserDefaults.standard.setVolatileDomain(muted, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        try await film("basecamp", BasecampView(camp: camp, mascot: mascot, calendar: {})
            .padding(28).frame(maxHeight: .infinity, alignment: .top).background(Theme.paper).font(Theme.body),
            size: CGSize(width: 792, height: 610), seconds: 5.2, dark: false,
            beats: [0.8, 1.9, 3.0].map { ($0, { camp.log() }) }, slow: 2)

        // The front card is the picked plugin, and the fan springs to each new pick.
        let ids = Plugins.available.map(\.id)
        defaults.set(ids.first ?? "", forKey: Plugins.pickedKey)
        let order = [1, 2, 3, 2, 1, 0].filter { $0 < ids.count }
        try await film("plugins", PluginsBoard().environment(app).defaultAppStorage(defaults).tint(Theme.accent),
                       size: CGSize(width: 1100, height: 640), seconds: Double(order.count) * 0.9 + 0.8,
                       beats: order.enumerated().map { k, i in (0.6 + Double(k) * 0.9, { defaults.set(ids[i], forKey: Plugins.pickedKey) }) })
    }
}

/// A film made of pictures: which one shows.
@MainActor @Observable final class FramePick {
    var at = 0
}

struct FramePickView: View {
    let pick: FramePick
    let frames: [NSImage]
    var body: some View {
        Image(nsImage: frames[pick.at]).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
    }
}

/// Points the test runner's Bundle.main resources at a folder (the mascot), then back.
enum ReleaseBundle {
    nonisolated(unsafe) static var folder: URL?
    nonisolated(unsafe) static var swapped = false
    static func use(_ url: URL?) {
        folder = url
        let want = url != nil
        guard want != swapped,
              let a = class_getInstanceMethod(Bundle.self, #selector(getter: Bundle.resourceURL)),
              let b = class_getInstanceMethod(Bundle.self, #selector(getter: Bundle.releaseShotsResourceURL)) else { return }
        method_exchangeImplementations(a, b)
        swapped = want
    }
}

extension Bundle {
    @objc dynamic var releaseShotsResourceURL: URL? {
        // After the swap this name calls the original getter.
        if self === Bundle.main, let f = ReleaseBundle.folder { return f }
        return releaseShotsResourceURL
    }
}

/// Silent songs of a real length, so the rows show their times.
enum ReleaseAudio {
    static func silence(_ url: URL, seconds: Double) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050,
                                                               AVNumberOfChannelsKey: 1])
        let n = AVAudioFrameCount(22050 * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n)!
        buf.frameLength = n
        buf.floatChannelData![0].update(repeating: 0, count: Int(n))
        try file.write(from: buf)
    }
}

/// The search scene's state: which hit the results page shows.
@MainActor @Observable final class SearchPick {
    var at = 0
}

struct SearchPickView: View {
    let pick: SearchPick
    let hits: [MediaSearch.Hit]
    let root: URL
    var body: some View {
        SearchPreview(hit: hits[pick.at], root: root, moments: [], open: { _ in }).id(pick.at)
    }
}

/// The chat's foot as it looks while the agent runs commands: its last words, the commands, the box.
@MainActor @Observable final class RunningDemo {
    var shown = 0
    var stopped = false
}

struct RunningDemoView: View {
    let demo: RunningDemo
    let commands = [AgentCommand(pid: 1, command: "npm run dev", seconds: 74, port: 5173),
                    AgentCommand(pid: 2, command: "python3 watch_renders.py --folder edits", seconds: 312)]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The preview runs at localhost:5173, and I'm watching edits/ for new renders. Stop either one below.")
                .font(Theme.sans(13.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                ForEach(Array(commands.prefix(demo.shown).enumerated()), id: \.element.id) { i, c in
                    if !(demo.stopped && i == 1) { AgentCommandChip(command: c) {} }
                }
            }
            HStack {
                Text("Ask Takes…").font(Theme.sans(13)).foregroundStyle(Theme.faint)
                Spacer()
            }
            .padding(.horizontal, 14).frame(height: 40)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
