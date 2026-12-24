import Foundation

/// The exact models behind Claude Code's own names (2026-12-23): "opus" always runs its newest Opus,
/// so the chat said only "Opus". Claude Code lists what each name runs now when a stream-json process
/// starts. That sends no message and costs nothing. The names are kept for the next launch.
enum ClaudeModels {
    static let key = "claudeModelNames"
    static let arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                            "--no-session-persistence", "--safe-mode", "--strict-mcp-config"]
    static let ask = #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n"

    /// "opus" → "Opus 5.6". Empty until the first answer.
    static var names: [String: String] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    @MainActor private static var last: Date?

    /// Reads the names again, at most once an hour: a Claude Code update can move a name to a new model.
    @MainActor static func refresh() {
        if let last, last.timeIntervalSinceNow > -3600 { return }
        last = .now
        Task.detached(priority: .utility) {
            guard let claude = Agents.path(.claude), let out = AgentCheck.run(claude, arguments, input: ask) else { return }
            let names = parse(out)
            guard !names.isEmpty, let d = try? JSONEncoder().encode(names) else { return }
            await MainActor.run { UserDefaults.standard.set(d, forKey: key) }
        }
    }

    static func parse(_ out: String) -> [String: String] {
        for line in out.split(whereSeparator: \.isNewline) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let r = (o["response"] as? [String: Any])?["response"] as? [String: Any],
                  let rows = r["models"] as? [[String: Any]] else { continue }
            var names: [String: String] = [:]
            for alias in ChatModel.claudeNames.map(\.id) {
                // The name can be missing when it is the default: that row still says which model it runs.
                let row = rows.first { $0["value"] as? String == alias }
                    ?? rows.first { ($0["resolvedModel"] as? String)?.contains("-\(alias)-") == true }
                guard let row else { continue }
                let shown = row["displayName"] as? String ?? ""
                if shown.lowercased().hasPrefix(alias), shown.contains(where: \.isNumber) { names[alias] = shown }
                else if let n = (row["resolvedModel"] as? String).flatMap(name) { names[alias] = n }
            }
            return names
        }
        return [:]
    }

    /// "claude-opus-5-6" → "Opus 5.6". A date at the end is not part of the version.
    static func name(_ id: String) -> String? {
        guard let m = id.firstMatch(of: #/claude-([a-z]+)-(\d{1,2})(?:-(\d{1,2}))?(?!\d)/#) else { return nil }
        return "\(m.1.capitalized) \(m.2)" + (m.3.map { ".\($0)" } ?? "")
    }
}
