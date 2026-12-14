import Testing
import SwiftUI
import AVFoundation
@testable import Takes

@Suite struct BasecampTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }
    private var noon: Date { calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))! }

    @Test func aRoundEndsOnceAtLocalMidnightEvenAcrossDST() throws {
        let morning = calendar.startOfDay(for: noon)
        for period in CampRound.Period.allCases where period != .open {
            var r = CampRound(3, period, now: morning, calendar: calendar)
            let end = try #require(r.end)
            #expect(end.timeIntervalSince(morning) == Double(period.rawValue * 24 - 1) * 3600)
            r.log(at: noon)
            r.log(at: end.addingTimeInterval(-1))
            #expect(!r.ended(end.addingTimeInterval(-1)))
            r.log(at: end)
            #expect(r.count == 2 && !r.won && r.ended(end))
            #expect(r.ended(end.addingTimeInterval(86400)))
        }
    }

    @Test func onePostWithoutADeadlineAndHighVolumeGoals() {
        var r = CampRound(0, .open, now: noon)
        #expect(r.end == nil && r.goal == 1)
        r.log(at: noon.addingTimeInterval(366 * 86400))
        #expect(r.won && r.finished != nil)
        r.undo()
        #expect(!r.won && r.finished == nil)
        var many = CampRound(1000, .today, now: noon, calendar: calendar)
        for _ in 0..<1002 { many.log(at: noon) }
        #expect(many.manual == 999 && many.won)
    }

    @Test func publishedPostsCountOnceAndUndoNeverRemovesAnAutomaticPost() throws {
        var r = CampRound(3, .today, now: noon, calendar: calendar)
        let end = try #require(r.end)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let post = Post(platform: "X", url: "https://x.test/one", at: noon.addingTimeInterval(3))
        var session = SessionSummary(url: folder.appending(path: "a"), title: "A", createdAt: noon, takeCount: 0,
                                     posts: [post, post, Post(platform: "LinkedIn", at: noon),
                                             Post(platform: nil, at: noon.addingTimeInterval(-1)),
                                             Post(platform: "TikTok", at: end), Post(platform: "IG", at: end.addingTimeInterval(1))])
        let copy = SessionSummary(url: folder.appending(path: "b"), title: "B", createdAt: noon, takeCount: 0, posts: [post])
        #expect(r.publications([folder: [session]], now: noon) == [noon])
        let dates = r.publications([folder: [session, copy]], now: end.addingTimeInterval(2))
        #expect(dates == [noon, post.at])
        r.reconcile(dates)
        r.reconcile(dates)
        r.log(at: noon.addingTimeInterval(10))
        #expect(r.won && r.automatic == 2)
        r.undo(); r.undo()
        #expect(r.count == 2 && !r.won)
        session.posts.append(Post(platform: "Other", at: noon.addingTimeInterval(11)))
        r.reconcile(r.publications([folder: [session]], now: end))
        #expect(r.won && r.finished == noon.addingTimeInterval(11))
        r.reconcile([])
        #expect(r.won)
    }

    @Test @MainActor func persistenceIsPerLibraryAndNeverChangesCalendar() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        PostingPlan.write(root, PostingPlan(days: ["tue"], time: "10:00", platforms: ["linkedin"]))
        let before = try Data(contentsOf: PostingPlan.file(root))
        let camp = Basecamp(root: root, defaults: defaults)
        camp.commit(3, .today, now: noon)
        camp.log(now: noon); camp.sync([noon]); camp.sync([noon])
        let resumed = Basecamp(root: root, defaults: defaults)
        #expect(resumed.round?.count == 2)
        #expect(Basecamp(root: root.appending(path: "other"), defaults: defaults).round == nil)
        resumed.log(now: noon); resumed.dismiss()
        #expect(Basecamp(root: root, defaults: defaults).round?.dismissed == true)
        resumed.commit(1, .week, now: noon.addingTimeInterval(60))
        #expect(resumed.round?.count == 0 && resumed.round?.dismissed == false)
        let after = try Data(contentsOf: PostingPlan.file(root))
        #expect(before == after)
    }

    @Test @MainActor func artworkPatchAndAllSevenSoundsLoadWithoutPlayback() throws {
        #expect(CampAssets.day != nil && CampAssets.sunset != nil && CampAssets.patch != nil)
        let template = try String(contentsOf: CampAssets.directory.appending(path: "patch.svg"), encoding: .utf8)
        let r = CampRound(125, .fortnight, now: noon, calendar: calendar)
        let svg = r.svg(template)
        #expect(svg.contains("125 POSTS") && svg.contains("IN TWO WEEKS") && !svg.contains("{{"))
        for sound in ["stamp", "summit"] + (0...4).map({ "step\($0)" }) {
            let audio = try AVAudioPlayer(contentsOf: CampAssets.directory.appending(path: sound + ".wav"))
            #expect(audio.numberOfChannels == 2)
            #expect(audio.duration > (sound == "summit" ? 2.8 : 0.8))
        }
    }
}

extension Snap {
    @Test(.enabled(if: snapDir != nil)) func basecampShots() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        let camp = Basecamp(root: root, defaults: defaults)
        let brand = NSImage(contentsOf: CampAssets.directory.deletingLastPathComponent().appending(path: "brand/mascot-512.png"))
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            let empty = Basecamp(root: root.appending(path: tag), defaults: defaults)
            func board(_ c: Basecamp, _ label: String, _ width: CGFloat = 980) {
                shoot("camp-\(label)-\(tag)", ScrollView { BasecampView(camp: c, mascot: brand, calendar: {}).padding(28) }.background(Theme.paper), size: CGSize(width: width, height: 660), dark: dark)
            }
            board(empty, "start")
            board(empty, "compact", 446)
            camp.commit(3, .today); camp.log(); camp.log()
            board(camp, "progress")
            func home(_ label: String) {
                shoot("camp-home-\(label)-\(tag)", StartPanel(last: "My first video", checkIn: AnyView(BasecampView(camp: camp, mascot: brand, home: true))), size: CGSize(width: 520, height: 650), dark: dark)
            }
            home("progress")
            camp.log()
            board(camp, "summit")
            home("summit")
            camp.commit(8, .week, now: Date.now.addingTimeInterval(-10 * 86400))
            board(camp, "recap")
        }
    }
}
