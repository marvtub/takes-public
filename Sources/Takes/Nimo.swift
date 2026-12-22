import Foundation
import Observation

enum NimoPose: String, CaseIterable {
    case idle = "Takes", thinking = "Thinking", finding = "Finding videos", reading = "Reading"
    case watching = "Watching video", editing = "Editing", writing = "Writing"
    case cut = "Edit ready", board = "Storyboard created", draft = "Post written"
    case post = "Post published", style = "Style saved"

    static let assistantName = Self.idle.rawValue

    var spokenLabel: String {
        self == .idle ? Self.assistantName : "\(Self.assistantName), \(rawValue)"
    }

    var isWin: Bool {
        switch self {
        case .cut, .board, .draft, .post, .style: true
        default: false
        }
    }

    static func activity(_ mood: LiveMascot.Mood, tool: String?) -> Self {
        switch mood {
        case .idle: return .idle
        case .thinking: return .thinking
        case .writing: return .writing
        case .working: break
        }
        // Tool display names, never the description, file name or assistant's prose.
        let name = tool?.components(separatedBy: " · ").first?.lowercased().replacingOccurrences(of: "_", with: " ")
        switch name {
        case "list sessions", "list projects", "search media", "grep", "glob", "websearch", "find tools": return .finding
        case "check edit", "watch video", "analyze video", "get frames", "open in app": return .watching
        case "render edit", "publish edit", "cut take", "rough cut", "export edit": return .editing
        case "write", "set post", "set storyboard", "set hooks": return .writing
        default: return .reading
        }
    }
}

struct NimoWin: Equatable {
    let pose: NimoPose
    var platforms: [String] = []
}

/// One parser per run. Match a write with its own successful Takes receipt. Closing an
/// abandoned tool, a scheduled time passing, or the assistant saying “done” never counts.
struct NimoSignals {
    private var pending: [String: NimoWin] = [:]
    private var seen: [NimoWin] = []
    var wins: [NimoWin] = []

    mutating func begin(_ id: String?, _ tool: String, _ args: [String: Any]) {
        guard let id, !id.isEmpty else { return }
        let action = args["action"] as? String
        switch tool {
        case "publish_edit": pending[id] = NimoWin(pose: .cut)
        case "set_storyboard": pending[id] = NimoWin(pose: .board)
        case "set_post" where args["variant"] == nil && (args["text"] != nil || args["tweets"] != nil):
            pending[id] = NimoWin(pose: .draft)
        case "create_style", "library":
            guard tool == "create_style" || action == "create_style" else { return }
            pending[id] = NimoWin(pose: .style)
        case "set_post_status", "set_published":
            let published = tool == "set_published" || action == "published"
            if published {
                guard args["published"] as? Bool != false else { return }
            } else {
                guard (action ?? "status") == "status", args["status"] as? String == "posted" else { return }
            }
            let platform = (args["platform"] as? String)?.lowercased() ?? (published ? "" : "linkedin")
            pending[id] = NimoWin(pose: .post, platforms: platform.isEmpty ? [] : [platform])
        default: break
        }
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        if let obj = value as? [String: Any] { return obj }
        guard let text = value as? String, text.utf8.count <= 64_000 else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    mutating func end(_ id: String, result: Any?, failed: Bool) {
        guard let win = pending.removeValue(forKey: id), !failed, !seen.contains(win) else { return }
        let envelope = result as? [String: Any]
        guard envelope?["isError"] as? Bool != true, envelope?["is_error"] as? Bool != true else { return }
        let content = envelope?["content"] ?? result
        let text = (content as? [[String: Any]])?.first?["text"] ?? content
        guard let out = Self.dictionary(text), out["error"] == nil else { return }
        switch win.pose {
        case .cut:
            guard let edit = out["edit"] as? String, edit.hasPrefix("edits/"), edit.hasSuffix(".mp4"),
                  out["recipe"] as? String == String(edit.dropLast(4)) + ".recipe.json", (out["version"] as? Int ?? 0) > 0 else { return }
        case .board:
            guard (out["shots"] as? Int ?? 0) > 0, out["ids"] != nil else { return }
        case .draft:
            guard let text = out["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  out["status"] as? String == "draft", out["file"] != nil else { return }
        case .post:
            let platform = win.platforms.first ?? ""
            let live = (out["published"] as? [[String: Any]])?.contains {
                (($0["platform"] as? String)?.lowercased() ?? "") == platform && $0["at"] != nil
            } ?? false
            guard live || (out["status"] as? String == "posted" && (out["platform"] as? String)?.lowercased() == platform) else { return }
        case .style:
            guard let name = out["style"] as? String, !name.isEmpty, out["library"] as? String == "style:" + name, out["path"] != nil else { return }
        default: return
        }
        seen.append(win)
        wins.append(win)
    }
}

/// Ephemeral, scoped to this chat. No saved messages, timers on the transcript, or replays on launch.
@MainActor @Observable final class NimoCelebration {
    private(set) var current: NimoWin?
    @ObservationIgnored private var queue: [NimoWin] = []
    @ObservationIgnored private var timer: Task<Void, Never>?

    func show(_ wins: [NimoWin]) {
        for win in wins {
            if win.pose == .post, current?.pose == .post { current?.platforms += win.platforms }
            else if win.pose == .post, let i = queue.firstIndex(where: { $0.pose == .post }) { queue[i].platforms += win.platforms }
            else { queue.append(win) }
        }
        if current == nil { advance() }
    }

    func clear() {
        timer?.cancel(); queue.removeAll(); current = nil
    }

    private func advance() {
        current = queue.isEmpty ? nil : queue.removeFirst()
        guard let pose = current?.pose else { return }
        let duration = pose == .cut ? 1250 : pose == .post ? 1600 : 1950
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(duration)) } catch { return }
            self?.advance()
        }
    }
}
