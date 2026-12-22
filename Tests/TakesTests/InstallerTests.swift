import Foundation
import Testing

struct InstallerTests {
    @Test func hardwareProbeAcceptsRosettaAndRejectsInvalidResults() throws {
        for (hardware, status, accepted) in [("1", "0", true), ("0", "0", false), ("invalid", "0", false), ("1", "1", false)] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let process = try fixture.run(replacement: "success", hardware: hardware, hardwareStatus: status)
            #expect((process.terminationStatus == 0) == accepted, Comment(rawValue: hardware + "/" + status))
            if !accepted { #expect(!fixture.calls.contains("hdiutil attach")) }
        }
    }

    @Test func optionalDownloadFailuresOpenVerifiedAppAndKeepStatus() throws {
        for failure in ["ffmpeg", "claude"] {
            let fixture = try Fixture(agentAvailable: failure != "claude", forceFFmpeg: failure == "ffmpeg")
            defer { fixture.remove() }
            let process = try fixture.run(replacement: "success", realMode: true, downloadFailure: failure)
            #expect(process.terminationStatus == (failure == "ffmpeg" ? 42 : 43))
            try fixture.expectInstalled("new app")
            #expect(fixture.calls.components(separatedBy: "open ").count - 1 == 1)
            #expect(fixture.calls.contains("open \(fixture.installed.path)"))
            #expect(fixture.output.contains("Open \(fixture.installed.path) and click Finish setup"))
            #expect(fixture.installRef == "abcdefghjk\n")
        }
    }

    @Test func optionalFailureInTestModeNeverOpensAndEarlyFailureNeverRecovers() throws {
        let testMode = try Fixture(agentAvailable: false)
        defer { testMode.remove() }
        let failed = try testMode.run(replacement: "success", downloadFailure: "claude")
        #expect(failed.terminationStatus == 43)
        #expect(!testMode.calls.contains("open "))
        #expect(testMode.output.contains("Finish setup"))

        let early = try Fixture()
        defer { early.remove() }
        let rejected = try early.run(copyFails: true, realMode: true)
        #expect(rejected.terminationStatus != 0)
        #expect(!early.calls.contains("open "))
        #expect(!early.output.contains("Optional setup did not finish"))
        try early.expectInstalled("working app")
    }

    @Test func healthyRealModeOpensOnceAndInterruptedSetupNeverOpens() throws {
        let healthy = try Fixture()
        defer { healthy.remove() }
        let completed = try healthy.run(replacement: "success", realMode: true)
        #expect(completed.terminationStatus == 0)
        #expect(healthy.calls.components(separatedBy: "open ").count - 1 == 1)
        #expect(!healthy.output.contains("Optional setup did not finish"))

        let interrupted = try Fixture(agentAvailable: false)
        defer { interrupted.remove() }
        let stopped = try interrupted.run(replacement: "success", realMode: true, downloadFailure: "signal")
        #expect(stopped.terminationStatus != 0)
        #expect(!interrupted.calls.contains("open "))
        #expect(!interrupted.output.contains("Optional setup did not finish"))
    }

    @Test func failedRecoveryOpenDoesNotReplaceOriginalStatus() throws {
        let fixture = try Fixture(agentAvailable: false)
        defer { fixture.remove() }
        let process = try fixture.run(replacement: "success", realMode: true, downloadFailure: "claude", openFails: true)
        #expect(process.terminationStatus == 43)
        #expect(fixture.calls.components(separatedBy: "open ").count - 1 == 1)
    }
    @Test func remoteDMGMustBePublisherAuthenticatedBeforeMount() throws {
        for signature in ["unsigned", "other"] {
            let fixture = try Fixture(signature: signature)
            defer { fixture.remove() }

            let process = try fixture.run(remote: true)

            #expect(process.terminationStatus != 0, Comment(rawValue: signature))
            #expect(!fixture.calls.contains("hdiutil attach"), Comment(rawValue: signature))
            try fixture.expectInstalled("working app")
        }
    }

    @Test(arguments: ["trusted", "developer-id"])
    func aPublisherSignedDMGIsAuthenticatedBeforeMount(signature: String) throws {
        let fixture = try Fixture(signature: signature)
        defer { fixture.remove() }

        let process = try fixture.run(remote: true, replacement: "success")

        #expect(process.terminationStatus == 0)
        let signature = try #require(fixture.calls.range(of: "codesign --verify --strict --all-architectures"))
        let verify = try #require(fixture.calls.range(of: "hdiutil verify"))
        let attach = try #require(fixture.calls.range(of: "hdiutil attach"))
        #expect(signature.lowerBound < verify.lowerBound)
        #expect(verify.lowerBound < attach.lowerBound)
    }

    @Test func aChangedClaudeInstallerIsNeverExecuted() throws {
        let fixture = try Fixture(agentAvailable: false)
        defer { fixture.remove() }

        let process = try fixture.run(replacement: "success")

        #expect(process.terminationStatus != 0)
        #expect(fixture.calls.contains("curl -fsSL -o"))
        #expect(fixture.calls.contains("https://claude.ai/install.sh"))
        #expect(!fixture.remoteProgramRan)
    }

    @Test func anUntrustedDownloadedClaudeIsNeverExecuted() throws {
        let fixture = try Fixture(
            agentAvailable: false,
            trustedClaudeInstaller: true,
            claudeSignature: "other")
        defer { fixture.remove() }

        let process = try fixture.run(replacement: "success")

        #expect(process.terminationStatus != 0)
        #expect(fixture.remoteProgramRan)
        #expect(fixture.calls.contains("Q6L2SF6YDW"))
        #expect(fixture.calls.contains("com.anthropic.claude-code"))
        #expect(!fixture.claudeProgramRan)
    }

    @Test func aPublisherSignedClaudeIsVerifiedBeforeInstallAndLogin() throws {
        let fixture = try Fixture(
            agentAvailable: false,
            trustedClaudeInstaller: true,
            claudeSignature: "trusted")
        defer { fixture.remove() }

        let process = try fixture.run(replacement: "success")

        #expect(process.terminationStatus == 0)
        let firstSignature = try #require(fixture.calls.range(of: "codesign --verify --strict --all-architectures -R="))
        let install = try #require(fixture.calls.range(of: "claude install"))
        let installedSignature = try #require(fixture.calls.range(
            of: "codesign --verify --strict --all-architectures -R=",
            options: .backwards))
        let login = try #require(fixture.calls.range(of: "claude auth login"))
        #expect(firstSignature.lowerBound < install.lowerBound)
        #expect(install.lowerBound < installedSignature.lowerBound)
        #expect(installedSignature.lowerBound < login.lowerBound)
        #expect(fixture.claudeProgramRan)
    }

    @Test func aFailedCopyKeepsTheInstalledApp() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let process = try fixture.run(copyFails: true)

        #expect(process.terminationStatus != 0)
        try fixture.expectInstalled("working app")
        #expect(!fixture.installed.appending(path: "partial").exists)
        #expect(!fixture.lockExists)
    }

    @Test func aFailedFinalReplacementKeepsTheInstalledApp() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let process = try fixture.run(replacement: "fail")

        #expect(process.terminationStatus != 0)
        try fixture.expectInstalled("working app")
        #expect(!fixture.lockExists)
        #expect(try fixture.stages().isEmpty)
    }

    @Test func anInterruptedReplacementRecoversItsStaleLockOnTheNextRun() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let interrupted = try fixture.run(replacement: "kill")
        #expect(interrupted.terminationReason == .uncaughtSignal)
        try fixture.expectInstalled("working app")
        #expect(fixture.lockExists)
        #expect(try !fixture.stages().isEmpty)

        let recovered = try fixture.run(replacement: "success")

        #expect(recovered.terminationStatus == 0)
        try fixture.expectInstalled("new app")
        #expect(!fixture.lockExists)
        #expect(try fixture.stages().isEmpty)
    }

    @Test func concurrentInstallersCannotBothRecoverTheSameStaleLock() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeStaleLock()

        let installers = [
            try fixture.start(replacement: "gated-success"),
            try fixture.start(replacement: "gated-success"),
        ]
        await fixture.until {
            fixture.readyCount == 2 || installers.contains { !$0.isRunning }
        }

        #expect(fixture.readyCount <= 1)
        #expect(installers.filter { $0.isRunning }.count <= 1)
        fixture.openGate()
        // After an await, waitUntilExit can stall on a different thread even after both children exited.
        await fixture.until { installers.allSatisfy { !$0.isRunning } }
        try #require(installers.allSatisfy { !$0.isRunning })

        let successes = installers.filter { $0.terminationStatus == 0 }.count
        #expect(successes <= 1)
        if successes == 0 {
            let recovered = try fixture.run(replacement: "success")
            #expect(recovered.terminationStatus == 0)
        }
        try fixture.expectInstalled("new app")
        #expect(!fixture.lockExists)
        #expect(try fixture.stages().isEmpty)
    }

#if os(macOS)
    @Test func successfulInstallUsesFoundationReplacement() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let process = try fixture.run(replacement: "foundation")

        #expect(process.terminationStatus == 0)
        try fixture.expectInstalled("new app")
        #expect(!fixture.lockExists)
        #expect(try fixture.stages().isEmpty)
    }
#endif

    private final class Fixture {
        let fm = FileManager.default
        let root: URL
        let apps: URL
        let installed: URL
        let lock: URL
        var lockExists: Bool { (try? locks().isEmpty) == false }
        var readyCount: Int {
            (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("ready.") }.count) ?? 0
        }
        private let fakeBin: URL
        private let dmg: URL
        private let download: URL
        private let script: URL
        private let gate: URL
        private let callsFile: URL
        private let outputFile: URL
        var output: String { (try? String(contentsOf: outputFile, encoding: .utf8)) ?? "" }
        var installRef: String { (try? String(contentsOf: root.appending(path: "home/Library/Application Support/Takes/install-ref"), encoding: .utf8)) ?? "" }
        private let remoteProgram: URL
        private let claudeProgram: URL
        private let claudeInstaller: URL
        private let signature: String
        private let trustedClaudeInstaller: Bool
        private let claudeSignature: String
        var calls: String { (try? String(contentsOf: callsFile, encoding: .utf8)) ?? "" }
        var remoteProgramRan: Bool { fm.fileExists(atPath: remoteProgram.path) }
        var claudeProgramRan: Bool { fm.fileExists(atPath: claudeProgram.path) }

        init(
            signature: String = "local",
            agentAvailable: Bool = true,
            trustedClaudeInstaller: Bool = false,
            claudeSignature: String = "other",
            forceFFmpeg: Bool = false
        ) throws {
            root = FileManager.default.temporaryDirectory.appending(path: "takes-installer-\(UUID().uuidString)")
            apps = root.appending(path: "Applications")
            installed = apps.appending(path: "Takes.app")
            lock = apps.appending(path: ".takes-install.lock")
            fakeBin = root.appending(path: "bin")
            dmg = root.appending(path: "Takes.dmg")
            download = root.appending(path: "download/Takes.app")
            gate = root.appending(path: "gate")
            callsFile = root.appending(path: "calls.log")
            outputFile = root.appending(path: "output.log")
            remoteProgram = root.appending(path: "remote-program-ran")
            claudeProgram = root.appending(path: "claude-program-ran")
            claudeInstaller = root.appending(path: "claude-install.sh")
            self.signature = signature
            self.trustedClaudeInstaller = trustedClaudeInstaller
            self.claudeSignature = claudeSignature
            let files = FileManager.default
            let source = try #require([
                URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/public/install.sh").standardized,
                URL(fileURLWithPath: files.currentDirectoryPath).appending(path: "scripts/public/install.sh"),
                URL(fileURLWithPath: files.currentDirectoryPath).appending(path: "install.sh"),
            ].first { files.fileExists(atPath: $0.path) })
            script = root.appending(path: "install.sh")
            try fm.createDirectory(at: installed, withIntermediateDirectories: true)
            try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
            try Data("working app".utf8).write(to: installed.appending(path: "marker"))
            try Data("\(signature)\n".utf8).write(to: dmg)
            try Data().write(to: callsFile)
            try """
            #!/bin/bash
            set -e
            touch "$TEST_CLAUDE_INSTALLER_RAN"
            binary_path="$TEST_CLAUDE_DOWNLOAD"
            printf '%s\n' '#!/bin/sh' 'echo "claude $*" >> "$TEST_CALLS"' 'touch "$TEST_CLAUDE_PROGRAM"' > "$binary_path"
            chmod +x "$binary_path"
            (cd "$HOME" && exec "$binary_path" install)
            version="$HOME/.local/share/claude/versions/test"
            mkdir -p "$HOME/.local/share/claude/versions" "$HOME/.local/bin"
            cp "$binary_path" "$version"
            ln -sf "$version" "$HOME/.local/bin/claude"

            """.write(to: claudeInstaller, atomically: true, encoding: .utf8)
            var contents = try String(contentsOf: source, encoding: .utf8).replacingOccurrences(
                of: "73626d901fb7862b9af4bd4ef373befc587321fc719ae06e3ee2c994ae66e04b",
                with: "6589e39e41589eab0ccdce8a414ee908522efca191238a4b75900489ca6d2218").replacingOccurrences(
                    of: "2c5506d110560bf618bbe88f678f2c2a0047c86a9c6585fc84976120b1de0b44",
                    with: "trusted-test-installer")
            let appsDefault = "apps=${TAKES_APPS:-/Applications}"
            try #require(contents.components(separatedBy: appsDefault).count == 2)
            contents = contents.replacingOccurrences(of: appsDefault, with: "apps=${TAKES_APPS:-$TEST_APPS}")
                .replacingOccurrences(of: "TAKES_INSTALL_TOKEN=\"\"", with: "TAKES_INSTALL_TOKEN=\"abcdefghjk\"")
            if forceFFmpeg {
                contents = contents.replacingOccurrences(of: "if command -v ffmpeg >/dev/null || [ -x \"$bin/ffmpeg\" ] || [ -x /opt/homebrew/bin/ffmpeg ]; then", with: "if false; then")
            }
            if !agentAvailable {
                contents = contents.replacingOccurrences(
                    of: "agent() { command -v \"$1\" 2>/dev/null || { [ -x \"$bin/$1\" ] && echo \"$bin/$1\"; } || true; }",
                    with: "agent() { true; }")
            }
            try contents.write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            try makeDownload()
            try makeCommands(agentAvailable: agentAvailable)
        }

        func run(remote: Bool = false, copyFails: Bool = false, replacement: String = "fail", realMode: Bool = false, hardware: String = "1", hardwareStatus: String = "0", downloadFailure: String = "", openFails: Bool = false) throws -> Process {
            let process = try start(remote: remote, copyFails: copyFails, replacement: replacement, realMode: realMode, hardware: hardware, hardwareStatus: hardwareStatus, downloadFailure: downloadFailure, openFails: openFails)
            process.waitUntilExit()
            return process
        }

        func start(remote: Bool = false, copyFails: Bool = false, replacement: String = "fail", realMode: Bool = false, hardware: String = "1", hardwareStatus: String = "0", downloadFailure: String = "", openFails: Bool = false) throws -> Process {
            let process = Process()
            if trustedClaudeInstaller && claudeSignature == "trusted" {
                // Login reads /dev/tty; give only this mock-auth fixture a controlling terminal.
                process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
                process.arguments = ["-q", "/dev/null", "/bin/bash", script.path]
            } else {
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = [script.path]
            }
            let osascript = replacement == "foundation"
                ? "/usr/bin/osascript"
                : fakeBin.appending(path: "osascript").path
            process.environment = ProcessInfo.processInfo.environment.merging([
                "HOME": root.appending(path: "home").path,
                "PATH": "\(fakeBin.path):/usr/bin:/bin:/usr/sbin:/sbin",
                "TAKES_APPS": apps.path,
                "TAKES_DMG": dmg.path,
                "TAKES_OSASCRIPT": osascript,
                "TAKES_PLISTBUDDY": fakeBin.appending(path: "PlistBuddy").path,
                "TEST_APP": download.path,
                "TEST_APPS": apps.path,
                "TEST_HARDWARE": hardware,
                "TEST_HARDWARE_STATUS": hardwareStatus,
                "TEST_DOWNLOAD_FAILURE": downloadFailure,
                "TEST_OPEN_FAILS": openFails ? "1" : "0",
                "TEST_COPY_FAIL": copyFails ? "1" : "0",
                "TEST_GATE": gate.path,
                "TEST_ROOT": root.path,
                "TEST_REPLACE_MODE": replacement,
                "TEST_CALLS": callsFile.path,
                "TEST_CLAUDE_INSTALLER": claudeInstaller.path,
                "TEST_CLAUDE_INSTALLER_RAN": remoteProgram.path,
                "TEST_CLAUDE_INSTALLER_TRUSTED": trustedClaudeInstaller ? "1" : "0",
                "TEST_CLAUDE_DOWNLOAD": root.appending(path: "claude-download").path,
                "TEST_CLAUDE_PROGRAM": claudeProgram.path,
                "TEST_CLAUDE_SIGNATURE": claudeSignature,
                "TEST_DMG": dmg.path,
                "TEST_DMG_SIGNATURE": signature,
            ]) { _, test in test }
            process.environment?["PATH"] = "\(fakeBin.path):/usr/bin:/bin:/usr/sbin:/sbin"
            if remote { process.environment?.removeValue(forKey: "TAKES_DMG") }
            if realMode { process.environment?.removeValue(forKey: "TAKES_APPS") }
            _ = fm.createFile(atPath: outputFile.path, contents: nil)
            let output = try FileHandle(forWritingTo: outputFile)
            process.standardOutput = output
            process.standardError = output
            try process.run()
            return process
        }

        func makeStaleLock() throws {
            try fm.createSymbolicLink(atPath: lock.path, withDestinationPath: "not-a-pid|stale")
        }

        func openGate() { _ = fm.createFile(atPath: gate.path, contents: nil) }

        func until(_ seconds: Double = 30, _ condition: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !condition() && Date() < end {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }

        func expectInstalled(_ marker: String) throws {
            #expect(try Data(contentsOf: installed.appending(path: "marker")) == Data(marker.utf8))
        }

        func stages() throws -> [URL] {
            try fm.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)
                .filter {
                    $0.lastPathComponent.hasPrefix(".takes-install.") &&
                        !$0.lastPathComponent.hasPrefix(".takes-install.lock")
                }
        }

        func locks() throws -> [URL] {
            try fm.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".takes-install.lock") }
        }

        func remove() { try? fm.removeItem(at: root) }

        private func makeDownload() throws {
            let executable = download.appending(path: "Contents/MacOS/Takes")
            try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("new app".utf8).write(to: download.appending(path: "marker"))
            try Data().write(to: executable)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            let plist: [String: Any] = [
                "CFBundleIdentifier": "de.marvinaziz.takes",
                "CFBundleExecutable": "Takes",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: download.appending(path: "Contents/Info.plist"))
        }

        private func makeCommands(agentAvailable: Bool) throws {
            try executable("""
            #!/bin/sh
            [ "$1" = -s ] && echo Darwin || echo x86_64
            """, named: "uname")
            try executable("""
            #!/bin/sh
            echo "$TEST_HARDWARE"
            exit "$TEST_HARDWARE_STATUS"
            """, named: "sysctl")
            try executable("""
            #!/bin/sh
            echo "open $*" >> "$TEST_CALLS"
            [ "$TEST_OPEN_FAILS" != 1 ]
            """, named: "open")
            try executable("#!/bin/sh\nexit 1", named: "pgrep")
            try executable("""
            #!/bin/sh
            echo 15.0
            """, named: "sw_vers")
            try executable("""
            #!/bin/bash
            echo "curl $*" >> "$TEST_CALLS"
            output=""
            while (( $# )); do
              if [[ $1 == -o ]]; then output=$2; shift 2; continue; fi
              url=$1
              shift
            done
            if [[ $TEST_DOWNLOAD_FAILURE == ffmpeg && $url == *ffmpeg.martin-riedl.de* ]]; then exit 42; fi
            if [[ $TEST_DOWNLOAD_FAILURE == claude && $url == https://claude.ai/install.sh ]]; then exit 43; fi
            if [[ $TEST_DOWNLOAD_FAILURE == signal && $url == https://claude.ai/install.sh ]]; then kill -TERM "$PPID"; exit 143; fi
            if [[ $url == https://claude.ai/install.sh ]]; then source=$TEST_CLAUDE_INSTALLER
            else source=$TEST_DMG; fi
            if [[ -n $output ]]; then /bin/cp "$source" "$output"
            else /bin/cat "$source"; fi
            """, named: "curl")
            try executable("""
            #!/bin/bash
            echo "codesign $*" >> "$TEST_CALLS"
            target=${!#}
            if [[ $target != *.dmg && $target != *.app ]]; then
              [[ $TEST_CLAUDE_SIGNATURE == trusted && $* == *Q6L2SF6YDW* && $* == *com.anthropic.claude-code* ]]
              exit
            fi
            if [[ $1 == --verify && $target == *.dmg && $* == *6WKMXP8G64* ]]; then
              [[ $TEST_DMG_SIGNATURE == developer-id ]]
              exit
            fi
            if [[ $1 == --verify && $target == *.dmg ]]; then
              [[ $TEST_DMG_SIGNATURE != unsigned ]]
              exit
            fi
            if [[ $1 == --display && $target == *.dmg ]]; then
              while (( $# )); do
                if [[ $1 == --extract-certificates=* ]]; then
                  prefix=${1#*=}
                  if [[ $TEST_DMG_SIGNATURE == trusted ]]; then printf 'trusted-certificate\n' > "${prefix}0"
                  else printf 'other-certificate\n' > "${prefix}0"; fi
                  exit
                fi
                shift
              done
              exit 1
            fi
            [[ $1 == --verify && $target == *.app ]]
            """, named: "codesign")
            try executable("""
            #!/bin/bash
            target=${!#}
            if [[ $target == *claude-install.sh && $TEST_CLAUDE_INSTALLER_TRUSTED == 1 ]]; then
              echo "trusted-test-installer  $target"
            else
              /usr/bin/shasum "$@"
            fi
            """, named: "shasum")
            try executable("""
            #!/bin/sh
            echo "hdiutil $*" >> "$TEST_CALLS"
            [ "$1" = verify ] && exit 0
            if [ "$1" = attach ]; then
              while [ "$#" -gt 0 ]; do
                if [ "$1" = -mountpoint ]; then
                  mkdir -p "$2"
                  /bin/cp -R "$TEST_APP" "$2/Takes.app"
                  exit 0
                fi
                shift
              done
            fi
            exit 0
            """, named: "hdiutil")
            try executable("""
            #!/bin/sh
            if [ "$TEST_COPY_FAIL" = 1 ]; then
              mkdir -p "$2"
              echo partial > "$2/partial"
              exit 1
            fi
            /bin/cp -R "$1" "$2"
            """, named: "ditto")
            try executable("""
            #!/bin/bash
            incoming="$4"
            installed="$5"
            backup="$6"
            case "$TEST_REPLACE_MODE" in
              fail) mv "$installed" "$backup"; exit 1 ;;
              kill) kill -KILL "$PPID"; exit 137 ;;
              gated-success)
                touch "$TEST_ROOT/ready.$PPID"
                while [ -d "$TEST_ROOT" ] && [ ! -e "$TEST_GATE" ]; do sleep 0.05; done
                rm -rf "$installed"; mv "$incoming" "$installed"
                ;;
              success) rm -rf "$installed"; mv "$incoming" "$installed" ;;
            esac
            """, named: "osascript")
            try executable("""
            #!/bin/sh
            case "$2" in
              *CFBundleIdentifier*) echo de.marvinaziz.takes ;;
              *CFBundleExecutable*) echo Takes ;;
            esac
            """, named: "PlistBuddy")
            try executable("#!/bin/sh\nexit 0", named: "xattr")
            try executable("#!/bin/sh\nexit 0", named: "ffmpeg")
            try executable("#!/bin/sh\nexit 0", named: "xcode-select")
            if agentAvailable {
                try executable("""
                #!/bin/sh
                [ "$1" = login ] && [ "$2" = status ] && echo 'Logged in'
                """, named: "codex")
            }
        }

        private func executable(_ contents: String, named name: String) throws {
            let url = fakeBin.appending(path: name)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }
}

private extension URL {
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}
