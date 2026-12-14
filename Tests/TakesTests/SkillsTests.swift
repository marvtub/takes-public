import Foundation
import SwiftUI
import Testing
@testable import Takes

/// The Skills plugin: reading, installing, updating and removing skills.
struct SkillsTests {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Where the shipped skills are: scripts/public/skills here, skills/ in the public copy.
    static func shipped(_ repo: URL) -> URL {
        let here = repo.appending(path: "scripts/public/skills")
        return FileManager.default.fileExists(atPath: here.path) ? here : repo.appending(path: "skills")
    }

    private func temp() -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func skill(_ dir: URL, _ name: String, _ body: String = "Do the thing.") throws -> URL {
        let d = dir.appending(path: name)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: \"Use when \(name).\"\n---\n\n\(body)\n".write(to: d.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        return d
    }

    @Test func readsTheFrontMatter() throws {
        let d = temp(); defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appending(path: "Odd Folder")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        try "---\nname: takes-video-edit\ndescription: >\n  Edit a video\n  in Takes.\nother: x\n---\nBody".write(to: f.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        let s = try #require(SkillShelf.read(f))
        #expect(s.name == "takes-video-edit")
        #expect(s.description == "Edit a video in Takes.")
        #expect(s.title == "Video edit")
        #expect(SkillShelf.read(d) == nil)
        #expect(SkillShelf.clean("../My Skill!") == "my-skill")
    }

    @Test func installsUpdatesAndRemoves() throws {
        let src = temp(), home = temp()
        defer { for d in [src, home] { try? FileManager.default.removeItem(at: d) } }
        let s = try #require(SkillShelf.read(try skill(src, "image-prompt")))
        #expect(SkillShelf.status(of: s, in: home) == .missing)
        try SkillShelf.install(s, source: SkillShelf.fromTakes, to: home)
        #expect(SkillShelf.status(of: s, in: home) == .installed)
        #expect(SkillShelf.source(of: home.appending(path: "image-prompt")) == "takes")
        // A newer copy in Takes: Update.
        try "changed".write(to: s.folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        let newer = SkillInfo(name: s.name, description: "", folder: s.folder)
        #expect(SkillShelf.status(of: newer, in: home) == .changed)
        try SkillShelf.install(newer, source: SkillShelf.fromTakes, to: home)
        #expect(SkillShelf.status(of: newer, in: home) == .installed)
        try SkillShelf.remove("image-prompt", from: home)
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "image-prompt").path))
    }

    @Test func leavesTheUsersOwnSkillAlone() throws {
        let src = temp(), home = temp()
        defer { for d in [src, home] { try? FileManager.default.removeItem(at: d) } }
        _ = try skill(home, "video-edit", "Mine.")
        let s = try #require(SkillShelf.read(try skill(src, "video-edit")))
        #expect(SkillShelf.status(of: s, in: home) == .yours(where: "~/.claude/skills"))
        #expect(throws: SkillShelf.Problem.self) { try SkillShelf.install(s, source: "takes", to: home) }
        #expect(throws: SkillShelf.Problem.self) { try SkillShelf.remove("video-edit", from: home) }
        #expect(try String(contentsOf: home.appending(path: "video-edit/SKILL.md"), encoding: .utf8).contains("Mine."))
    }

    /// The user's own video-edit in their notes repo counts as Takes' takes-video-edit.
    @Test func aShortNameCountsAsTheSame() throws {
        let src = temp(), home = temp(), life = temp()
        defer { for d in [src, home, life] { try? FileManager.default.removeItem(at: d) } }
        let project = life.appending(path: "notes/.claude/skills")
        _ = try skill(project, "video-edit")
        let s = try #require(SkillShelf.read(try skill(src, "takes-video-edit")))
        #expect(SkillShelf.status(of: s, in: home, project: project) == .yours(where: "notes"))
        #expect(SkillShelf.status(of: s, in: home) == .missing)
        #expect(SkillsSettings.short("Edit a video in Takes. Use when the user asks.") == "Edit a video in Takes")
    }

    @Test func addsEverySkillInARepoFolder() throws {
        let src = temp(), home = temp()
        defer { for d in [src, home] { try? FileManager.default.removeItem(at: d) } }
        _ = try skill(src.appending(path: "skills"), "one")
        _ = try skill(src.appending(path: "skills"), "two")
        try FileManager.default.createDirectory(at: src.appending(path: ".git"), withIntermediateDirectories: true)
        let names = try SkillShelf.add(folder: src, to: home)
        #expect(names == ["one", "two"])
        #expect(SkillShelf.source(of: home.appending(path: "one")) == src.path)
        #expect(throws: SkillShelf.Problem.self) { try SkillShelf.add(folder: home.appending(path: "nothing"), to: home) }
    }

    /// A skill the pack's repo dropped goes when the pack updates; the user's own skill stays.
    @Test func anUpdateDropsWhatTheRepoRemoved() throws {
        let home = temp(); defer { try? FileManager.default.removeItem(at: home) }
        let pack = SkillPack.hyperframes
        for n in ["hyperframes", "hyperframes-core"] {
            let s = try #require(SkillShelf.read(try skill(temp(), n)))
            try SkillShelf.install(s, source: pack.repo, to: home)
        }
        _ = try skill(home, "grill-me")
        SkillShelf.prune(pack, keeping: ["hyperframes", "reverse-any-video"], in: [home])
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: home.appending(path: "hyperframes/SKILL.md").path))
        #expect(!fm.fileExists(atPath: home.appending(path: "hyperframes-core").path))
        #expect(fm.fileExists(atPath: home.appending(path: "grill-me/SKILL.md").path))
    }

    /// A pack is one switch: on when Takes installed any of its skills, the user's own when they
    /// put its main skill there, and off takes only what Takes installed.
    @Test func aPackIsOneSwitch() throws {
        let home = temp(); defer { try? FileManager.default.removeItem(at: home) }
        let pack = SkillPack.hyperframes
        #expect(SkillShelf.status(of: pack, in: home) == .missing)
        for n in ["hyperframes", "hyperframes-cli"] {
            let s = try #require(SkillShelf.read(try skill(temp(), n)))
            try SkillShelf.install(s, source: pack.repo, to: home)
        }
        _ = try skill(home, "grill-me")
        #expect(SkillShelf.status(of: pack, in: home) == .installed)
        try SkillShelf.remove(pack, from: [home])
        #expect(SkillShelf.status(of: pack, in: home) == .missing)
        #expect(FileManager.default.fileExists(atPath: home.appending(path: "grill-me/SKILL.md").path))
        _ = try skill(home, "hyperframes")
        #expect(SkillShelf.status(of: pack, in: home) == .yours(where: "~/.claude/skills"))
        #expect(throws: Never.self) { try SkillShelf.remove(pack, from: [home]) }
        #expect(FileManager.default.fileExists(atPath: home.appending(path: "hyperframes/SKILL.md").path))
    }

    @Test func readsGitHubLinks() throws {
        let a = try #require(SkillShelf.gitHub("github.com/anthropics/skills"))
        #expect(a.repo.absoluteString == "https://github.com/anthropics/skills.git" && a.branch == nil && a.path.isEmpty)
        let b = try #require(SkillShelf.gitHub("https://github.com/anthropics/skills/tree/main/skills/pdf"))
        #expect(b.branch == "main" && b.path == "skills/pdf")
        let c = try #require(SkillShelf.gitHub("https://github.com/o/r/blob/dev/x/SKILL.md"))
        #expect(c.branch == "dev" && c.path == "x")
        #expect(SkillShelf.gitHub("owner/repo.git")?.repo.absoluteString == "https://github.com/owner/repo.git")
        #expect(SkillShelf.gitHub("example.com") == nil)
        #expect(SkillShelf.gitHub("hello") == nil)
        // The HyperFrames pack's link reads too.
        do {
            let g = try #require(SkillShelf.gitHub(SkillPack.hyperframes.link))
            #expect(g.repo.absoluteString == "https://github.com/heygen-com/hyperframes.git")
            #expect(g.branch == "main" && g.path == "skills")
        }
    }

    /// The skills build.sh puts in the app, each with a name and a description, and the image
    /// prompt finder is there. All public since 2026-10-13.
    @Test func theCatalogIsWhole() throws {
        let names = SkillShelf.list(in: Self.shipped(repo))
        #expect(Set(names.map(\.name)).isSuperset(of: ["takes-video-edit", "takes-storyboard", "takes-image-prompt", "takes-ai-video"]))
        for s in names {
            #expect(!s.description.isEmpty, "\(s.name) needs a description")
            #expect(s.name == s.folder.lastPathComponent, "\(s.name) sits in a folder of another name")
        }
        #expect(FileManager.default.fileExists(atPath: Self.shipped(repo).appending(path: "takes-image-prompt/scripts/find_prompts.py").path))
    }

    /// The newest raea release's tag, from GitHub's list (canaries count).
    @Test func readsRaeasNewestTag() {
        let json = #"[{"tag_name":"v0.1.0-canary.2","prerelease":true},{"tag_name":"v0.1.0-canary.1"}]"#
        #expect(RaeaEngine.tag(fromReleases: Data(json.utf8)) == "v0.1.0-canary.2")
        #expect(RaeaEngine.tag(fromReleases: Data("[]".utf8)) == nil)
        #expect(RaeaEngine.tag(fromReleases: Data(#"{"message":"rate limit"}"#.utf8)) == nil)
    }

    /// Off removes only the engine Takes installed, with its link; a raea the user installed stays.
    @Test func raeaOffKeepsTheUsersOwnEngine() throws {
        let fm = FileManager.default
        let root = temp(); defer { try? fm.removeItem(at: root) }
        let home = root.appending(path: ".raea"), bin = root.appending(path: "bin").path
        try fm.createDirectory(at: home.appending(path: "bin"), withIntermediateDirectories: true)
        try "x".write(to: home.appending(path: "bin/raea"), atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin + "/raea", withDestinationPath: home.appending(path: "bin/raea").path)
        try RaeaEngine.remove(home: home, bin: bin)
        #expect(fm.fileExists(atPath: home.path))
        try "takes".write(to: home.appending(path: RaeaEngine.marker), atomically: true, encoding: .utf8)
        try RaeaEngine.remove(home: home, bin: bin)
        #expect(!fm.fileExists(atPath: home.path))
        #expect((try? fm.destinationOfSymbolicLink(atPath: bin + "/raea")) == nil)
    }
}

extension Snap {
    /// The Plugins board with the Skills plugin's list: one installed, one to install, one of the user's own.
    @Test(.enabled(if: snapDir != nil)) func pluginsPage() throws {
        let fm = FileManager.default
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cat = fm.temporaryDirectory.appending(path: "snapcat-\(UUID().uuidString)"), home = fm.temporaryDirectory.appending(path: "snaphome-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: cat); try? fm.removeItem(at: home) }
        try fm.createDirectory(at: cat, withIntermediateDirectories: true)
        for d in ["takes-video-edit", "takes-storyboard", "takes-image-prompt"] {
            try fm.copyItem(at: SkillsTests.shipped(repo).appending(path: d), to: cat.appending(path: d))
        }
        let life = home.appending(path: "x/notes/.claude/skills")
        for n in ["video-edit", "storyboard", "journal"] {
            try fm.createDirectory(at: life.appending(path: n), withIntermediateDirectories: true)
            try "---\nname: \(n)\ndescription: Mine.\n---\n".write(to: life.appending(path: "\(n)/SKILL.md"), atomically: true, encoding: .utf8)
        }
        // HyperFrames on, as the first launch leaves it.
        let hf = home.appending(path: "hyperframes")
        try fm.createDirectory(at: hf, withIntermediateDirectories: true)
        try "---\nname: hyperframes\ndescription: Video from HTML.\n---\n".write(to: hf.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        try SkillPack.hyperframes.repo.write(to: hf.appending(path: SkillShelf.marker), atomically: true, encoding: .utf8)
        let own = home.appending(path: "grill-me")
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        try "---\nname: grill-me\ndescription: Ask hard questions about a plan until it holds.\n---\n".write(to: own.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        let view = ScrollView {
            SkillsSettings(catalogDir: cat, homeDir: home, projectDir: life).padding(20)
        }.background(Theme.paper)
        shoot("plugins-skills", view, size: CGSize(width: 580, height: 520))
        shoot("plugins-skills-dark", view, size: CGSize(width: 580, height: 520), dark: true)
        shoot("plugins-page", PluginsBoard().background(Theme.canvas).environment(AppModel()), size: CGSize(width: 940, height: 640))
    }
}

/// Downloads a real public repo. Off by default: TAKES_NET=1 swift test --filter SkillsNet
struct SkillsNet {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_NET"] != nil)) func addsFromGitHub() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "skillsnet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let names = try await SkillShelf.add(gitHub: "https://github.com/anthropics/skills/tree/main/skills/pdf", to: home)
        #expect(names == ["pdf"])
        #expect(SkillShelf.source(of: home.appending(path: "pdf")) == "https://github.com/anthropics/skills")
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "pdf/.git").path))
        await #expect(throws: SkillShelf.Problem.self) { try await SkillShelf.add(gitHub: "github.com/marvtub/no-such-repo-xyz", to: home) }
    }

    /// The real HyperFrames repo still keeps its skills where the pack looks.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_NET"] != nil)) func downloadsHyperFrames() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "skillsnet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let names = try await SkillShelf.install(SkillPack.hyperframes, to: home)
        #expect(names.contains("hyperframes") && names.contains("hyperframes-cli"))
        #expect(SkillShelf.status(of: SkillPack.hyperframes, in: home) == .installed)
    }

    /// The real raea repo keeps its skills where the pack looks, and its newest release installs
    /// and runs on this Mac.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_NET"] != nil)) func downloadsRaea() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "raeanet-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let names = try await SkillShelf.add(gitHub: SkillPack.raea.link, to: root.appending(path: "skills"))
        #expect(names.contains("raea") && names.contains("raea-bevy"))
        let home = root.appending(path: ".raea"), bin = root.appending(path: "bin").path
        try await RaeaEngine.install(home: home, bin: bin)
        #expect(RaeaEngine.version(in: home) != nil && RaeaEngine.ours(home))
        #expect(Setup.run(bin + "/raea", ["--help"]).1.contains("raea render"))
    }
}

/// The cards on top of the Plugins board (2026-11-14).
struct PluginsCarouselTests {
    @Test func cardsSitOnALoopAroundTheFrontOne() {
        #expect((0..<7).map { PluginsCarousel.offset($0, front: 0, count: 7) } == [0, 1, 2, 3, -3, -2, -1])
        #expect((0..<7).map { PluginsCarousel.offset($0, front: 5, count: 7) } == [2, 3, -3, -2, -1, 0, 1])
        #expect(PluginsCarousel.offset(0, front: 0, count: 0) == 0)
    }

    @Test func everyCardHasAKind() {
        #expect(PluginsCarousel.kind("higgsfield", hasBoard: false) == "AI video")
        #expect(PluginsCarousel.kind("feedback", hasBoard: true) == "Board")
        #expect(PluginsCarousel.kind("whatever", hasBoard: false) == "Add-on")
    }

    /// To look at: `TAKES_SNAPSHOT=/dir ./test.sh --filter PluginsCarouselTests`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] != nil)) @MainActor func board() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for f in (try? FileManager.default.contentsOfDirectory(at: repo.appending(path: "assets/fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"]!)
        let size = CGSize(width: 1180, height: 760)
        for dark in [false, true] {
            let host = NSHostingView(rootView: AnyView(PluginsBoard().environment(AppModel()).frame(width: size.width, height: size.height).background(Theme.canvas)))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(1500))
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            window.orderOut(nil)
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: dark ? "plugins-carousel-dark.png" : "plugins-carousel.png"))
        }
    }

    /// The front card's motion layers, one shot per kind (drawn with the layer tree, so the Core
    /// Animation layers show): `TAKES_SNAPSHOT=/dir ./test.sh --filter PluginsCarouselTests`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] != nil)) @MainActor func motion() async throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"]!)
        let before = UserDefaults.standard.string(forKey: Plugins.pickedKey)
        defer { UserDefaults.standard.set(before, forKey: Plugins.pickedKey) }
        let size = CGSize(width: 1180, height: 300)
        for (id, dark) in [("voices", false), ("sfx", false), ("sfx", true), ("replicate", false), ("skills", true), ("cutout", false), ("feedback", false)] {
            UserDefaults.standard.set(id, forKey: Plugins.pickedKey)
            let host = NSHostingView(rootView: AnyView(PluginsBoard().environment(AppModel()).frame(width: size.width, height: 760, alignment: .top).background(Theme.canvas)))
            host.frame = NSRect(x: 0, y: 0, width: size.width, height: 760)
            let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: 760),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(900))
            host.layoutSubtreeIfNeeded()
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: 760 * 2, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
            ctx.translateBy(x: 0, y: 760 * 2)
            ctx.scaleBy(x: 2, y: -2)
            window.contentView?.layer?.presentation()?.render(in: ctx) ?? window.contentView?.layer?.render(in: ctx)
            window.orderOut(nil)
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "plugins-motion-\(id)\(dark ? "-dark" : "").png"))
        }
    }
}
