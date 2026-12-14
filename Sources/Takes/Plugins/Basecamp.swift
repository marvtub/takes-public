import SwiftUI
import AVFoundation

/// A single promise, not a repeating schedule. The end is the next local midnight after
/// the last day, fixed at commitment so travelling can't shorten the round.
struct CampRound: Codable, Equatable {
    enum Period: Int, Codable, CaseIterable {
        case open = 0, today = 1, week = 7, fortnight = 14
        var title: String {
            switch self {
            case .open: "No deadline"
            case .today: "Today"
            case .week: "One week"
            case .fortnight: "Two weeks"
            }
        }
        var patch: String {
            switch self {
            case .open: "AT MY PACE"
            case .today: "IN ONE DAY"
            case .week: "IN ONE WEEK"
            case .fortnight: "IN TWO WEEKS"
            }
        }
    }

    let goal: Int
    let period: Period
    let start: Date
    let end: Date?
    let zone: TimeZone
    private(set) var manual = 0
    private(set) var automatic = 0
    private(set) var finished: Date?
    var dismissed = false

    init(_ goal: Int, _ period: Period, now: Date = .now, calendar: Calendar = .current) {
        self.goal = min(999, max(1, goal))
        self.period = period
        start = now
        zone = calendar.timeZone
        end = period == .open ? nil : calendar.date(byAdding: .day, value: period.rawValue, to: calendar.startOfDay(for: now))
    }

    var count: Int { min(goal, automatic + manual) }
    var won: Bool { count == goal }
    func ended(_ now: Date) -> Bool { won || now >= (end ?? .distantFuture) }
    var posts: String { goal == 1 ? "1 post" : "\(goal) posts" }
    var dates: String {
        guard let end else { return "Open goal" }
        let style = Date.FormatStyle(date: .omitted, time: .omitted, timeZone: zone).month(.abbreviated).day()
        let first = start.formatted(style)
        return period == .today ? first : first + " – " + end.addingTimeInterval(-1).formatted(style)
    }
    var progress: String { "\(count) of \(goal)" + (period == .today && !ended(.now) ? " today" : goal == 1 ? " post" : " posts") }

    mutating func log(at now: Date) {
        guard now >= start, !ended(now) else { return }
        manual += 1
        if won { finished = now }
    }

    mutating func undo() {
        guard manual > 0 else { return }
        manual -= 1
        if !won { finished = nil; dismissed = false }
    }

    /// Session publications include “somewhere else” and settled queue posts. Never add the
    /// queue again. A link can appear later, and a session can be renamed or cleaned up.
    func publications(_ groups: [URL: [SessionSummary]], now: Date) -> [Date] {
        var links = Set<String>(), places = Set<String>(), dates: [Date] = []
        for session in groups.values.joined() {
            for post in session.posts where post.at >= start && post.at <= now && post.at < (end ?? .distantFuture) {
                let key = session.url.path + "#" + (post.platform ?? "").lowercased()
                guard places.insert(key).inserted else { continue }
                if let url = post.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty,
                   !links.insert(url).inserted { continue }
                dates.append(post.at)
            }
        }
        return dates.sorted()
    }

    mutating func reconcile(_ dates: [Date]) {
        guard dates.count > automatic, automatic < goal else { return }
        automatic = min(goal, dates.count)
        if won, finished == nil { finished = dates[goal - manual - 1] }
    }

    func svg(_ template: String) -> String {
        let year = (finished ?? start).formatted(Date.FormatStyle(timeZone: zone).year())
        return template.replacingOccurrences(of: "{{POSTS}}", with: posts.uppercased())
            .replacingOccurrences(of: "{{RANGE}}", with: dates)
            .replacingOccurrences(of: "{{PERIOD}}", with: period.patch + "  •  " + year)
    }
}

/// Local to this Mac and library. Neither a check-in nor a new round writes a post or plan.json.
@MainActor @Observable final class Basecamp {
    private static var current: (URL, Basecamp)?
    static func shared(_ root: URL) -> Basecamp {
        if let (url, camp) = current, url == root { return camp }
        let camp = Basecamp(root: root)
        current = (root, camp)
        return camp
    }

    private let defaults: UserDefaults
    private let key: String
    private(set) var round: CampRound? {
        didSet {
            guard oldValue != round, let round else { return }
            defaults.set(try? JSONEncoder().encode(round), forKey: key)
        }
    }
    init(root: URL, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "basecamp.round." + root.standardizedFileURL.path
        round = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(CampRound.self, from: $0) }
    }

    func commit(_ goal: Int, _ period: CampRound.Period, now: Date = .now) {
        let r = CampRound(goal, period, now: now)
        round = r
        ConsistencyStore.say("Basecamp: I’m in for \(r.posts). \(period.title).")
    }
    func log(now: Date = .now) {
        guard let r = round, !r.ended(now) else { return }
        round?.log(at: now)
        ConsistencyStore.say("Logged one post outside Takes. \(r.count + 1) of \(r.goal).")
    }
    func undo() {
        guard let r = round, r.manual > 0 else { return }
        round?.undo()
        ConsistencyStore.say("Undid the last Basecamp check-in.")
    }
    func sync(_ dates: [Date]) {
        guard let r = round, dates.count > r.automatic, r.automatic < r.goal else { return }
        round?.reconcile(dates)
        if let updated = round, updated.count > r.count {
            ConsistencyStore.say("Basecamp counted published posts. \(updated.count) of \(r.goal).")
        }
    }
    func dismiss() {
        round?.dismissed = true
        ConsistencyStore.say("Finished this Basecamp round. No new goal set.")
    }
}

@MainActor enum CampAssets {
    static let directory: URL = {
        #if DEBUG
        if Bundle.main.bundleURL.pathExtension != "app" {
            return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../assets/basecamp").standardizedFileURL
        }
        #endif
        return Bundle.main.bundleURL.appending(path: "Contents/Resources/Basecamp")
    }()
    static let day = NSImage(contentsOf: directory.appending(path: "day.png"))
    static let sunset = NSImage(contentsOf: directory.appending(path: "sunset.png"))
    static let patch = NSImage(contentsOf: directory.appending(path: "patch.png"))
    static let soundKey = "basecamp.sound"
    private static var player: AVAudioPlayer?
    static func stop() { player?.stop() }
    static func play(_ name: String) {
        stop()
        guard UserDefaults.standard.object(forKey: soundKey) as? Bool != false else { return }
        player = try? AVAudioPlayer(contentsOf: directory.appending(path: name + ".wav"))
        player?.volume = 0.48
        player?.play()
    }
}
