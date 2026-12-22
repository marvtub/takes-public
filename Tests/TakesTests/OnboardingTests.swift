import AppKit
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Takes

extension ChatRunTests {
    // The welcome as a new user goes through it (2026-10-06): when it shows, the pages, and what the
    // two buttons on the last page make. A fake claude stands in for the chat. In ChatRunTests: it
    // sets the one fake claude, so it must not run beside those tests.
    @MainActor @Suite(.serialized) struct OnboardingTests {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "takes-welcome-\(UUID().uuidString)")
        let flow = Onboarding.shared
        let setup = Setup.shared

        func fresh() throws -> AppModel {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            UserDefaults.standard.removeObject(forKey: Onboarding.doneKey)
            flow.shown = false; flow.page = 0
            let app = AppModel()
            app.library.setRoot(root)
            return app
        }

        func cleanup() {
            UserDefaults.standard.removeObject(forKey: Onboarding.doneKey)
            flow.shown = false
            ClaudeChat.claudeOverride = nil
            try? FileManager.default.removeItem(at: root)
        }

        func ready(ffmpeg: Setup.Status = .ok) { setup.agent = .ok; setup.signedIn = .ok; setup.ffmpeg = ffmpeg; setup.devTools = .ok }

        private var samples: URL {
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../assets/onboarding").standardizedFileURL
        }

        @Test func sampleWorksWithoutSetupAndReplayStartsOver() async throws {
            defer { cleanup() }
            let app = try fresh()
            flow.show()
            for part in SamplePart.allCases {
                let file = samples.appending(path: part.file)
                let video = AVURLAsset(url: file.appendingPathExtension("mp4"))
                let duration = try await video.load(.duration)
                let sound = try await video.loadTracks(withMediaType: .audio)
                #expect(sound.isEmpty)
                #expect(duration > part.start)
                if part == .original { #expect(duration == SamplePart.map.start) }
                #expect(NSImage(contentsOf: file.appendingPathExtension("jpg")) != nil)
                flow.sample = part
            }
            flow.matchStyle()
            #expect(flow.matching && flow.ownStage && flow.look == nil && flow.page == 3)
            flow.show()
            #expect(flow.page == 0 && !flow.matching && flow.sample == nil)
            #expect(app.library.current == nil && app.library.projects.isEmpty)
        }

        @Test func importingCopiesTheTakeAndLeavesTheAskUnsent() async throws {
            defer { cleanup() }
            let app = try fresh()
            app.library.createProject(Demo.project)
            flow.show()
            let url = samples.appending(path: "svalbard.mp4")
            await flow.importVideo(url, app: app)
            let doc = try #require(app.library.current)
            let take = try #require(doc.meta.takes.first)
            #expect(!flow.shown && !flow.importing && doc.meta.title == "svalbard")
            #expect(doc.projectName == "Inbox" && take.keeper && take.number == 1)
            #expect(FileManager.default.contentsEqual(atPath: url.path, andPath: doc.fileURL(take).path))
            #expect(app.preview == doc.fileURL(take) && app.chats.docked && app.chats.open)
            let chat = app.chats.chat(doc.url)
            #expect(chat.draft.contains("captions") && !chat.running && !chat.messages.contains { $0.role == .user })
            let saved = SessionDoc(url: doc.url).meta.takes
            #expect(saved.map(\.file) == [take.file] && saved.first?.keeper == true)
        }

        @Test func sidebarHighlightsOnlyVisibleHome() throws {
            defer { cleanup() }
            let app = try fresh()
            app.chooseMode(.record)
            #expect(!app.homeSelected)
            app.showHome()
            #expect(app.homeSelected && app.library.projects.isEmpty)
            app.board = .styles
            #expect(!app.homeSelected)
            app.showHome()
            #expect(app.homeSelected && app.library.projects.isEmpty)
            _ = try #require(app.startFromHome(text: "A script"))
            #expect(!app.homeSelected)
            app.showHome()
            #expect(app.homeSelected && app.library.sessions.count == 1)
        }

        @Test func homeWaitsForWordsAndContinuesWithoutARecap() throws {
            defer { cleanup() }
            let app = try fresh()
            app.chooseMode(.record)
            #expect(app.preparingTake && app.library.current == nil)
            app.showHome()
            #expect(app.atHome && app.library.projects.isEmpty)
            #expect(app.startFromHome(text: "   ") == nil)
            let doc = try #require(app.startFromHome(text: "My first line"))
            #expect(doc.script == "My first line" && !app.chats.onRecord)
            let video = doc.url.appending(path: "cut.mp4")
            try Data().write(to: video)
            app.jump(to: video, at: 2.75)
            app.showHome()
            #expect(app.atHome && app.preview == nil)
            let last = try #require(SessionView.latest(app.library.sessions))
            app.continueEditing(last)
            #expect(app.library.current?.url == doc.url && app.preview?.path == video.path)
            #expect(app.pendingSeek == 2.75 && !app.chats.onRecord)
            #expect(app.library.current?.script == "My first line")
            #expect(app.library.sessions.count == 1)
        }

        @Test func homeImportsWithoutRunningWelcomeOrStartingAChat() async throws {
            defer { cleanup() }
            let app = try fresh()
            let url = samples.appending(path: "svalbard.mp4")
            await flow.importVideo(url, app: app, fromHome: true)
            let doc = try #require(app.library.current)
            let take = try #require(doc.meta.takes.first)
            #expect(FileManager.default.contentsEqual(atPath: url.path, andPath: doc.fileURL(take).path))
            #expect(app.preview == doc.fileURL(take) && app.pendingSeek == 0)
            #expect(!flow.shown && !app.chats.onRecord && app.chats.chat(doc.url).draft.isEmpty)
            #expect(!UserDefaults.standard.bool(forKey: Onboarding.doneKey))
        }

        @Test func welcomeKeepsShortcutsOffTheStage() throws {
            defer { cleanup() }
            let app = try fresh()
            flow.show()
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: Key.space))
            #expect(app.handleKey(event) === event)
            #expect(!app.scrolling)
        }

        @Test func badVideoAndClosedWelcomeLeaveNoSession() async throws {
            defer { cleanup() }
            let app = try fresh()
            flow.show()
            let bad = root.appending(path: "bad.mov")
            try Data("broken".utf8).write(to: bad)
            await flow.importVideo(bad, app: app)
            #expect(flow.shown && flow.importError != nil && !flow.importing)
            flow.finish()
            await flow.importVideo(samples.appending(path: "svalbard.mp4"), app: app)
            #expect(app.library.current == nil && app.library.projects.isEmpty)
        }

        @Test func showsOnceToANewLibraryOnly() throws {
            defer { cleanup() }
            let app = try fresh()
            flow.startIfNew(app.library)
            #expect(flow.shown && flow.page == 0)
            flow.finish()
            #expect(!flow.shown)
            flow.startIfNew(app.library)
            #expect(!flow.shown, "closed once, it stays closed")

            // Someone who has used Takes already never sees it, and it is marked done for good.
            UserDefaults.standard.removeObject(forKey: Onboarding.doneKey)
            _ = app.library.createProject("Videos")
            flow.startIfNew(app.library)
            #expect(!flow.shown)
            #expect(UserDefaults.standard.bool(forKey: Onboarding.doneKey))
        }

        /// Skip, Esc and "Look around first" all end in finish(): from any page it closes, and stays
        /// closed at the next launch.
        @Test func skipClosesFromEveryPageForGood() throws {
            defer { cleanup() }
            let app = try fresh()
            for page in 0..<Onboarding.pages {
                UserDefaults.standard.removeObject(forKey: Onboarding.doneKey)
                flow.show(); flow.go(page)
                flow.finish()
                #expect(!flow.shown, "page \(page)")
                flow.startIfNew(app.library)
                #expect(!flow.shown && UserDefaults.standard.bool(forKey: Onboarding.doneKey), "page \(page)")
            }
        }

        /// 2026-10-15 (Product Hunt, newest macOS): Skip "did nothing" and after Write my script the
        /// welcome would not go, so the app had to be quit. A welcome on its way out kept taking every
        /// click until its exit animation ended; an exit that never ends left the window dead.
        @Test func aClosingWelcomeLetsClicksThrough() async throws {
            defer { cleanup() }
            let app = try fresh()
            final class Taps { var n = 0 }
            let taps = Taps()
            let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 960, height: 700), styleMask: [.borderless],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ZStack {
                Button { taps.n += 1 } label: { Color.gray.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                OnboardingLayer()
            }.environment(app))
            w.orderFrontRegardless()
            defer { w.orderOut(nil) }
            func click() {
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    w.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: 30, y: 30), modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0)!)
                }
            }
            flow.show()
            try await Task.sleep(for: .milliseconds(600))
            click()
            try await Task.sleep(for: .milliseconds(50))
            #expect(taps.n == 0, "the open welcome keeps the window out of reach")
            flow.finish()
            try await Task.sleep(for: .milliseconds(50))
            click()
            try await Task.sleep(for: .milliseconds(50))
            #expect(taps.n == 1, "the window answers at once, before the fade ends")
        }

        @Test func pagesStopAtBothEnds() throws {
            defer { cleanup() }
            _ = try fresh()
            flow.show()
            flow.go(-1); #expect(flow.page == 0)
            flow.go(1); #expect(flow.page == 1 && flow.forward)
            flow.go(3); flow.go(4); #expect(flow.page == 3)
            flow.go(1); #expect(flow.page == 1 && !flow.forward)
            flow.show(); #expect(flow.page == 0, "the menu item starts it from the first page")
        }

        @Test func writingNeedsClaudeButNotFFmpeg() {
            ready(ffmpeg: .missing)
            #expect(Onboarding.canWrite)
            setup.signedIn = .missing
            #expect(!Onboarding.canWrite)
            setup.agent = .missing; setup.signedIn = .ok
            #expect(!Onboarding.canWrite)
        }

        @Test func writeMyScriptOpensASessionOnRecordAndAsksTheChat() async throws {
            defer { cleanup() }
            let app = try fresh()
            ready()
            let fake = root.appending(path: "claude")
            try """
            #!/bin/bash
            cat > /dev/null
            echo '{"type":"system","subtype":"init"}'
            echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Your script is in the session."}]}}'
            echo '{"type":"result","subtype":"success","result":"","modelUsage":{}}'
            """.write(to: fake, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            // claudeOverride is one global that ChatRunTests and ZBenchStream also set while this runs,
            // so check what the chat sent, not what this fake received.
            ClaudeChat.claudeOverride = fake.path
            SessionMode.set(.post)
            flow.show(); flow.go(2)
            flow.postOn = .shorts

            flow.write("   ", app: app)
            #expect(flow.shown && app.library.current == nil, "an empty idea does nothing")

            // Takes writes while the look is picked: the welcome stays, the session is there.
            flow.write("  How I plan my week ", app: app)
            #expect(flow.shown)
            flow.write("How I plan my week", app: app)
            #expect(app.library.sessions.count == 1, "the same idea twice makes one session")
            flow.look = "Cinematic"
            flow.done(app: app)
            #expect(!flow.shown)
            #expect(UserDefaults.standard.bool(forKey: Onboarding.doneKey))
            #expect(app.library.projects.map(\.name) == ["Inbox"])
            let doc = try #require(app.library.current)
            #expect(app.library.sessions.map(\.url) == [doc.url])
            #expect(doc.meta.title == "How I plan my week" && doc.meta.named, "named after the idea, so it is not renamed under the chat")
            #expect(doc.url.lastPathComponent.hasSuffix("how-i-plan-my-week"))
            #expect(UserDefaults.standard.string(forKey: "rightTab") == SessionMode.write.rawValue, "the script shows next to the chat")
            #expect(app.chats.open && app.chats.docked)
            let chat = app.chats.chat(doc.url)
            #expect(chat.messages.first { $0.role == .user }?.text == Onboarding.ask("How I plan my week", on: .shorts))
            #expect(Onboarding.ask("x", on: .shorts).contains("9:16"), "where it goes sets the shape and length")
            let project = doc.url.deletingLastPathComponent()
            let picked = StyleLib.json(StyleLib.project(project).appending(path: "project.json"))["style"] as? String
            #expect(picked == "Cinematic", "the look goes to the project, so every video in it uses it")
            let end = Date().addingTimeInterval(10)
            while chat.running && Date() < end { try await Task.sleep(for: .milliseconds(50)) }
            #expect(!chat.running)
            #expect(chat.messages.contains { $0.role == .claude && $0.text == "Your script is in the session." })
        }

        /// Before setup is done the session is made and named; the ask waits and goes once the agent is ready.
        @Test func writeWaitsForSetup() async throws {
            defer { cleanup() }
            let app = try fresh()
            setup.agent = .missing; setup.signedIn = .missing
            flow.show(); flow.go(2)
            flow.write("A tool I use every day", app: app)
            let doc = try #require(app.library.sessions.first)
            #expect(doc.title == "A tool I use every day")
            let chat = app.chats.chat(doc.url)
            #expect(!chat.messages.contains { $0.role == .user })
            ClaudeChat.claudeOverride = "/usr/bin/false"
            ready()
            let end = Date().addingTimeInterval(4)
            while !chat.messages.contains(where: { $0.role == .user }) && Date() < end { try await Task.sleep(for: .milliseconds(100)) }
            #expect(chat.messages.first { $0.role == .user }?.text == Onboarding.ask("A tool I use every day", on: flow.postOn))
        }

        @Test func suggestionsReadTheAgentsLines() {
            let got = Onboarding.parse("""
            Here are three:
            1. The one question I ask every new client | story | Easy to say on camera
            - 3 tools that save my studio 5 hours | LIST | Good for Shorts
            The biggest mistake of my first year | LESSON | LinkedIn likes these
            A fourth one | LIST | too many
            """)
            #expect(got.map(\.title) == ["The one question I ask every new client", "3 tools that save my studio 5 hours",
                                          "The biggest mistake of my first year"])
            #expect(got.map(\.kind) == ["STORY", "LIST", "LESSON"])
        }

        /// "Your own": Done hands the dropped files to the Styles chat and the board's Making card.
        @Test func yourOwnLookGoesToTheStylesChat() throws {
            defer { cleanup(); UserDefaults.standard.removeObject(forKey: "styleMakingSince") }
            let app = try fresh()
            // Never the real Styles chat: its history is one file for the whole Mac.
            var sent: [String] = []
            Onboarding.askStyles = { _, text in sent.append(text) }
            defer { Onboarding.askStyles = { app, text in app.chats.styles.send(text, title: "Styles", onStage: nil) } }
            ready()
            flow.show(); flow.go(3)
            flow.look = nil
            flow.ownFiles = [URL(fileURLWithPath: "/tmp/a.mov")]
            flow.ownWords = "yellow words"
            flow.done(app: app)
            #expect(!flow.shown)
            #expect(sent == [StylesBoard.makeAsk("/tmp/a.mov yellow words")])
            #expect(UserDefaults.standard.double(forKey: "styleMakingSince") > 0)
        }

        @Test func recordWithoutAScriptOpensAnEmptySessionOnRecord() throws {
            defer { cleanup() }
            let app = try fresh()
            setup.agent = .missing  // recording works before setup
            SessionMode.set(.post)
            flow.show(); flow.go(2)
            flow.recordNow(app: app)
            #expect(!flow.shown)
            #expect(app.library.current != nil)
            #expect(UserDefaults.standard.string(forKey: "rightTab") == SessionMode.record.rawValue)
            #expect(!app.chats.chat(app.library.current!.url).messages.contains { $0.role == .user })
        }
    }
}
