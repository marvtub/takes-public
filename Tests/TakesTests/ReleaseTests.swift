import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Takes

struct ReleaseTests {
    @Test func failedReleaseRemovesItsTemporaryFiles() throws {
        let fm = FileManager.default
        let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..")
        let script = repo.appending(path: "scripts/public/release.sh").standardizedFileURL
        guard fm.fileExists(atPath: script.path) else { return } // The public export excludes release machinery.
        let root = fm.temporaryDirectory.appending(path: "takes-release-\(UUID().uuidString)")
        let bin = root.appending(path: "bin")
        let home = root.appending(path: "home")
        let source = root.appending(path: "source")
        let temporary = root.appending(path: "temporary")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let mktemp = bin.appending(path: "mktemp")
        try """
        #!/bin/bash
        set -eu
        dir="$RELEASE_TEST_TMP/release-run"
        mkdir "$dir"
        printf '%s\n' "$dir"
        """.write(to: mktemp, atomically: true, encoding: .utf8)
        let git = bin.appending(path: "git")
        try """
        #!/bin/bash
        set -e
        case "${3:-} ${4:-}" in
          "worktree add")
            work="$7"
            mkdir -p "$work/scripts/public"
            printf 'raise SystemExit(1)\n' > "$work/scripts/public/export.py"
            ;;
          "worktree remove")
            target="${!#}"
            rm -rf "$target"
            ;;
        esac
        """.write(to: git, atomically: true, encoding: .utf8)
        let gh = bin.appending(path: "gh")
        try "#!/bin/bash\nexit 1\n".write(to: gh, atomically: true, encoding: .utf8)
        for file in [mktemp, git, gh] {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [script.path]
        process.environment = [
            "HOME": home.path,
            "PATH": "\(bin.path):/usr/bin:/bin",
            "RELEASE_TEST_TMP": temporary.path,
            "TAKES_REPO": source.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus != 0)
        #expect(!fm.fileExists(atPath: temporary.appending(path: "release-run").path))
    }

    @Test func aBrokenMCPBundleStopsBeforeTheReleaseIsPublished() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appending(path: "scripts/public/release.sh")
        guard FileManager.default.fileExists(atPath: path.path) else { return } // The public copy omits this admin script.
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appending(path: "takes-release-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: fixture) }
        let checkout = fixture.appending(path: "checkout/scripts/public")
        let source = fixture.appending(path: "source")
        let publicRepo = fixture.appending(path: "takes-public")
        let commands = fixture.appending(path: "commands")
        let home = fixture.appending(path: "home")
        for directory in [checkout, source, publicRepo.appending(path: ".git"), commands, home] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        try #"""
import sys
if "--check-notes" in sys.argv:
    print("### Fixes\n- Test release")
else:
    print("Clean: test export")
"""#.write(to: checkout.appending(path: "export.py"), atomically: true, encoding: .utf8)
        try #"""
import os
from pathlib import Path
Path(os.environ["MCPB_CALLED"]).write_text("called")
raise SystemExit(23)
"""#.write(to: checkout.appending(path: "mcpb.py"), atomically: true, encoding: .utf8)
        // Apple accepts the app and the DMG; the real upload and wait are tested in scripts/public/tests.
        try "print('accepted')\n".write(to: checkout.appending(path: "notarize.py"), atomically: true, encoding: .utf8)
        try #"""
#!/bin/bash
mkdir -p build.noindex/Takes.app build.noindex/Takes.dSYM
"""#.write(to: publicRepo.appending(path: "build.sh"), atomically: true, encoding: .utf8)

        func command(_ name: String, _ body: String) throws {
            let file = commands.appending(path: name)
            try body.write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try command("git", #"""
#!/bin/bash
if [[ " $* " == *" worktree add "* ]]; then
  args=("$@")
  work=${args[$((${#args[@]} - 2))]}
  mkdir -p "$work"
  cp -R "$FIXTURE_CHECKOUT/." "$work/"
elif [[ " $* " == *" rev-parse "* ]]; then
  echo deadbee
fi
"""#)
        try command("gh", #"""
#!/bin/bash
printf '%s\n' "$*" >> "$GH_CALLS"
exit 1
"""#)
        try command("uvx", #"""
#!/bin/bash
mkdir -p scripts/public/dmg
printf day > scripts/public/dmg/background.tiff
printf night > scripts/public/dmg/background-night.tiff
touch "${@: -1}"
"""#)
        // Satisfy signing preflight locally: this test exercises the later MCP bundle failure.
        try command("curl", #"""
#!/bin/bash
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "-o" ]]; then touch "$2"; exit 0; fi
  shift
done
exit 1
"""#)
        try command("codesign", #"""
#!/bin/bash
for arg in "$@"; do
  if [[ "$arg" == --extract-certificates=* ]]; then touch "${arg#--extract-certificates=}0"; fi
done
exit 0
"""#)
        // A Developer ID in the keychain, a notary profile that works, and Gatekeeper says yes.
        try command("security", #"""
#!/bin/bash
echo '  1) ABC "Developer ID Application: Test (6WKMXP8G64)"'
"""#)
        try command("xcrun", "#!/bin/bash\nexit 0\n")
        try command("spctl", "#!/bin/bash\nexit 0\n")
        try command("hdiutil", #"""
#!/bin/bash
if [[ $1 == attach ]]; then
  mnt=${@: -2:1}
  mkdir -p "$mnt/Takes.app"
  if [[ ${!#} == *Night.dmg ]]; then printf night; else printf day; fi > "$mnt/.background.tiff"
fi
"""#)
        try command("shasum", #"""
#!/bin/bash
printf '%s\n' '73626d901fb7862b9af4bd4ef373befc587321fc719ae06e3ee2c994ae66e04b'
"""#)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: publicRepo.appending(path: "build.sh").path)

        let process = Process()
        let stdout = Pipe(), stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [path.path]
        process.standardOutput = stdout
        process.standardError = stderr
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = fixture.appending(path: "home").path
        environment["PATH"] = "\(commands.path):\(environment["PATH"] ?? "/usr/bin:/bin")"
        environment["TAKES_REPO"] = source.path
        environment["FIXTURE_CHECKOUT"] = fixture.appending(path: "checkout").path
        environment["GH_CALLS"] = fixture.appending(path: "gh-calls").path
        environment["MCPB_CALLED"] = fixture.appending(path: "mcpb-called").path
        process.environment = environment
        try process.run()
        process.waitUntilExit()

        let error = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let calls = (try? String(contentsOf: fixture.appending(path: "gh-calls"), encoding: .utf8)) ?? ""
        #expect(process.terminationStatus == 1)
        #expect(fm.fileExists(atPath: fixture.appending(path: "mcpb-called").path))
        #expect(error.contains("MCP bundle failed: the release was not published"))
        #expect(!calls.contains("release create"))
    }

    @Test func commandQuotesTheRepoAndRunsMainsScript() {
        let c = Releaser.command("/Users/a b/it's")
        #expect(c.contains("git -C '/Users/a b/it'\\''s' fetch -q origin"))
        #expect(c.contains("TAKES_REPO='/Users/a b/it'\\''s' bash <(git -C '/Users/a b/it'\\''s' show origin/main:scripts/public/release.sh)"))
        // The approve script runs from main too.
        do {
            let c = Releaser.command("/r", script: "approve-notes.sh")
            #expect(c.hasSuffix("bash <(git -C '/r' show origin/main:scripts/public/approve-notes.sh)"))
        }
    }

    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    func feed(_ lines: [String], media: Bool = false) -> ReleaseRun {
        var r = ReleaseRun(media: media, started: Self.t0)
        for (i, l) in lines.enumerated() { r.read(l, at: Self.t0.addingTimeInterval(Double(i) * 10)) }
        return r
    }

    @Test func aLiveReleaseThatFailsVerificationIsNotRetriedAsAPublication() {
        var r = feed(["▸ Publishing the GitHub release", "@tag v1", "@url https://x.test/release",
                      "▸ Checking the live update and installer", "FAIL: Website latest tag does not match v1"])
        r.end(ok: false, at: Self.t0)
        #expect(r.failure.title == "Already public. Live check failed.")
        #expect(r.failure.items.first?.contains("Website latest") == true)
        #expect(!r.canRetryPublication)
    }

    @Test func aPreparedReleaseDoesNotCountTheBuildTwice() {
        let prepared = feed(["▸ Getting the latest main", "▸ Checking the prepared download", "▸ Pushing the public repo"])
        #expect(!prepared.steps.contains { $0.title == "Testing the copy" || $0.title == "Waiting for Apple's check" })
        #expect(prepared.current?.title == "Pushing the public repo")
    }

    @Test func readsTheStepsTheTestCountAndTheRelease() {
        var r = feed(["@log /tmp/release.log", "▸ Getting the latest main", "▸ Removing personal data",
                      "· Clean: 76 files rewritten, no personal values left.", "▸ Testing the copy", "· Python tests",
                      "· Building the app", "· tests 1", "· tests 2"])
        #expect(r.steps.map(\.title) == ["Getting the latest main", "Removing personal data", "Testing the copy",
                                         "Building the download", "Waiting for Apple's check", "Pushing the public repo",
                                         "Publishing the GitHub release"])
        #expect(r.current?.title == "Testing the copy")
        #expect(r.detail == "Building the app")
        #expect(r.tests == 2)
        #expect(r.log == "/tmp/release.log")
        #expect(r.steps[0].ended != nil && r.steps[3].started == nil)
        for l in ["▸ Building the download", "▸ Waiting for Apple's check", "▸ Pushing the public repo",
                  "▸ Publishing the GitHub release",
                  "@tag v2026.10.6", "@url https://github.com/marvtub/takes-public/releases/tag/v2026.10.6",
                  "Released: v2026.10.6 (abc Release)"] { r.read(l, at: Self.t0.addingTimeInterval(200)) }
        r.end(ok: true, at: Self.t0.addingTimeInterval(300))
        #expect(r.outcome == .released)
        #expect(r.tag == "v2026.10.6")
        #expect(r.url?.lastPathComponent == "v2026.10.6")
        #expect(r.errors.isEmpty)
        #expect(r.steps.allSatisfy { $0.ended != nil })
    }

    @Test func nothingNewIsNotAFailure() {
        var r = feed(["▸ Testing the copy", "Nothing new since the last release."])
        r.end(ok: true, at: Self.t0.addingTimeInterval(60))
        #expect(r.outcome == .nothingNew)
    }

    @Test func aStepTheAppDoesNotKnowGoesAfterTheLastStartedOne() {
        let r = feed(["▸ Getting the latest main", "▸ Signing the app"])
        #expect(r.steps[1].title == "Signing the app")
        #expect(r.current?.title == "Signing the app")
    }

    /// The release that stopped on 2026-10-06, as the sheet showed it.
    @Test func aStoppedReleaseNamesTheFailedTestsInPlainWords() {
        var r = feed(["▸ Getting the latest main", "▸ Removing personal data", "· Clean: 77 files", "▸ Testing the copy",
                      "FAIL: test_a_voice_is_found_by_the_start_of_its_name_and_becomes_the_default (test_elevenlabs.ElevenLabs.test_a_voice_is_found_by_the_start_of_its_name_and_becomes_the_default)",
                      "ValueError: No voice 'Zed' in the ElevenLabs account.",
                      "FAIL: test_voiceover_reads_the_script_into_a_versioned_wav_with_the_voice_noted (test_elevenlabs.ElevenLabs.test_voiceover_reads_the_script_into_a_versioned_wav_with_the_voice_noted)",
                      "FAILED (failures=2, skipped=4)", "…", "MCP tests failed", "Tests failed in the public copy."])
        r.end(ok: false, at: Self.t0.addingTimeInterval(120))
        #expect(r.outcome == .failed)
        #expect(r.failedStep?.title == "Testing the copy")
        let why = r.failure
        #expect(why.title == "2 tests failed in the public copy")
        #expect(why.items == ["A voice is found by the start of its name and becomes the default",
                              "Voiceover reads the script into a versioned wav with the voice noted"])
    }

    @Test func onlyAnExactLocalDraftCommitCanReachTheReviewCard() {
        let sha = String(repeating: "bc", count: 20)
        #expect(Releaser.draftRevision("@draft " + sha) == sha)
        for invalid in ["@draft origin/main", "@draft --help", "@draft deadbeef", "@draft " + sha + "^"] {
            #expect(Releaser.draftRevision(invalid) == nil)
        }
    }

    @Test func unapprovedNotesStopTheReleaseBeforeTheTests() {
        var r = feed(["▸ Getting the latest main", "▸ Checking the release notes", "Release notes not ready:",
                      "- The notes are not approved (approved: no)."])
        r.end(ok: false, at: Self.t0.addingTimeInterval(30))
        #expect(r.failedStep?.title == "Checking the release notes")
        #expect(r.failure.title == "The release notes are not approved yet")
        #expect(r.failure.items.count == 1 && r.failure.items[0].hasPrefix("The notes are not approved"))
    }

    @Test func swiftTestFailuresAndBuildErrorsReadPlainly() {
        var r = feed(["▸ Testing the copy", "✘ Test theNextArticleUsesALoadedPage() failed after 3.2 seconds with 1 issue.",
                      "✘ Test theNextArticleUsesALoadedPage() recorded an issue at A.swift:3:1"])
        r.end(ok: false, at: Self.t0)
        #expect(r.failure.items == ["The next article uses a loaded page"])
        var b = feed(["▸ Testing the copy", "/x/Sources/Takes/Foo.swift:3:9: error: cannot find 'Bar' in scope"])
        b.end(ok: false, at: Self.t0)
        #expect(b.failure.title == "It stopped with an error")
        #expect(b.failure.items == ["cannot find 'Bar' in scope"])
    }

    @Test func theBarFollowsTimeAndFinishedTests() {
        let e = ReleaseEstimates(times: [:], tests: 100)
        var r = ReleaseRun(media: false, started: Self.t0)
        r.read("▸ Getting the latest main", at: Self.t0)
        r.read("▸ Removing personal data", at: Self.t0.addingTimeInterval(6))
        r.read("▸ Testing the copy", at: Self.t0.addingTimeInterval(21))
        let a = r.fraction(now: Self.t0.addingTimeInterval(30), estimates: e)
        r.read("· tests 50", at: Self.t0.addingTimeInterval(200))
        let b = r.fraction(now: Self.t0.addingTimeInterval(200), estimates: e)
        #expect(a > 0.03 && a < b && b < 0.99)
        let left = r.remaining(now: Self.t0.addingTimeInterval(200), estimates: e) ?? 0
        // Half the tests, then the build, Apple's check (about 6 min), the push and the release.
        #expect(left > 450 && left < 1000)
    }

    /// The row and its popover in each state, as PNGs. TAKES_RELEASE_SHOTS=/tmp/shots ./test.sh --filter ReleaseTests
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["TAKES_RELEASE_SHOTS"] != nil))
    func shots() async throws {
        _ = NSApplication.shared
        let dir = ProcessInfo.processInfo.environment["TAKES_RELEASE_SHOTS"]!
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")
        for f in (try? FileManager.default.contentsOfDirectory(at: repo.appending(path: "assets/fonts"), includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
        let now = Date()
        func at(_ s: Double) -> Date { now.addingTimeInterval(-s) }
        var running = ReleaseRun(media: false, started: at(160))
        running.read("@log /Users/you/Library/Logs/Takes/release.log", at: at(160))
        running.read("▸ Getting the latest main", at: at(160))
        running.read("▸ Removing personal data", at: at(154))
        running.read("▸ Testing the copy", at: at(140))
        running.read("· tests 126", at: at(1))
        var failed = feed(["@log /Users/you/Library/Logs/Takes/release.log", "▸ Getting the latest main", "▸ Removing personal data", "▸ Testing the copy",
                           "FAIL: test_a_voice_is_found_by_the_start_of_its_name_and_becomes_the_default (x)",
                           "ValueError: No voice 'Zed' in the ElevenLabs account.",
                           "FAIL: test_voiceover_reads_the_script_into_a_versioned_wav_with_the_voice_noted (x)",
                           "FAILED (failures=2, skipped=4)", "MCP tests failed", "Tests failed in the public copy."])
        failed.end(ok: false, at: Self.t0.addingTimeInterval(170))
        var done = feed(["▸ Getting the latest main", "▸ Removing personal data", "▸ Testing the copy", "▸ Building the download",
                         "▸ Waiting for Apple's check", "▸ Pushing the public repo", "▸ Publishing the GitHub release", "@tag v2026.10.6",
                         "@url https://github.com/marvtub/takes-public/releases/tag/v2026.10.6"])
        done.end(ok: true, at: Self.t0.addingTimeInterval(80))
        let r = Releaser.shared
        defer { r.run = nil }
        for (name, run) in [("running", running), ("failed", failed), ("released", done)] {
            r.run = run
            for dark in [true, false] {
                let view = HStack(alignment: .top, spacing: 24) {
                    ReleaseRow().frame(width: 240)
                    ReleaseDetail(releaser: r).background(Theme.raised).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(20).frame(width: 680, height: 520, alignment: .topLeading)
                .background(Theme.surface).foregroundStyle(Theme.ink)
                let host = NSHostingView(rootView: AnyView(view))
                host.frame = NSRect(x: 0, y: 0, width: 680, height: 520)
                let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 680, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                w.contentView = host
                w.orderFrontRegardless()
                try await Task.sleep(for: .milliseconds(600))
                host.layoutSubtreeIfNeeded()
                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: rep)
                w.orderOut(nil)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appending(path: "release-\(name)\(dark ? "" : "-light").png"))
            }
        }
    }
}

struct ReleaseNotesTests {
    @Test func theCardShowsTheLinesWithoutTheHeader() {
        let file = "---\nsince: 5be30e5\nthrough: 6a4b490\napproved: no\n---\n\n### Help\n- Takes Help opens a guide\n"
        #expect(ReleaseRun.notesBody(file) == "### Help\n- Takes Help opens a guide")
        #expect(ReleaseRun.notesBody("### Chat\n- Stop button\n") == "### Chat\n- Stop button")
    }

    @Test func theCardFindsThePicturesOfTheNotes() {
        let body = "### Welcome\n![The four pages](media/welcome.webp)\n- A new welcome\n\n### Chat\n  ![Stop](media/chat-commands.png)  \n- ![not a picture line](x)"
        #expect(ReleaseRun.notesMedia(body) == ["welcome.webp", "chat-commands.png"])
    }
}

/// TAKES_SNAPSHOT=dir draws the stopped release with its notes to approve, light and dark (2026-10-24).
@MainActor
struct ReleaseNotesShots {
    @Test func onlyAReadyDownloadCanLeaveReviewAfterPreparationStarts() {
        let r = Releaser()
        for state in [Releaser.Preparation.working, .failed, .ready] {
            r.preparation = state
            #expect(r.canApprove == (state == .ready))
        }
        r.approving = true
        #expect(!r.canApprove)
    }

    @Test func notesToApprove() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let r = Releaser()
        var run = ReleaseRun(media: false, started: Date().addingTimeInterval(-2))
        for l in ["▸ Getting the latest main", "▸ Checking the release notes", "Release notes not ready:",
                  "- the user has not approved the notes (approved: no). Show them to him; on his yes set approved: yes and push."] {
            run.read(l, at: Date())
        }
        run.end(ok: false, at: Date())
        r.run = run
        r.notes = "### Welcome\n- A new four-page welcome shows what Takes does and how it looks\n\n### Help\n- Help > Takes Help opens a short guide and the list of shortcuts"
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for err in [nil, "Release notes not ready:\n- A personal value: The user"] {
                r.preparation = err == nil ? (name == "light" ? .working : .ready) : .failed
                r.approveError = err
                let host = NSHostingView(rootView: ReleaseDetail(releaser: r).background(Theme.surface))
                host.appearance = NSAppearance(named: look)
                host.frame = NSRect(x: 0, y: 0, width: 412, height: 820)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appending(path: "release-notes-\(name)\(err == nil ? "" : "-error").png"))
            }
        }
    }
}
