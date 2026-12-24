import Foundation

/// What Takes does, in plain words: "Read 3 files", "Cutting the silences". The Mac app and the
/// iPhone app compile this one file (ios/project.yml), so both say the same (2026-12-22: the phone
/// still showed "Bash · …"). Foundation only.
enum StepWords {
    /// "Bash · Cut the silences" → ("Bash", "Cut the silences"); "get comments" → ("get comments", nil).
    static func split(_ line: String) -> (String, String?) {
        let parts = line.components(separatedBy: " · ")
        let tool = parts[0].replacingOccurrences(of: "_", with: " ")
        let detail = parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil
        return (tool, detail?.isEmpty == true ? nil : detail)
    }

    /// The words while the step runs and once it is done. `raw`: a Bash line that is the command
    /// itself, not a description; it shows as a chip.
    static func words(_ tool: String, details: [String], count n: Int) -> (run: String, done: String, raw: Bool) {
        let d = details.first
        let q = d.map { "“\($0)”" }
        switch tool {
        case "Read":
            return n > 1 ? ("Reading \(n) files", "Read \(n) files", false) : ("Reading \(d ?? "a file")", "Read \(d ?? "a file")", false)
        case "Edit", "MultiEdit":
            return n > 1 ? ("Editing \(n) files", "Edited \(n) files", false) : ("Editing \(d ?? "a file")", "Edited \(d ?? "a file")", false)
        case "Write":
            return n > 1 ? ("Writing \(n) files", "Wrote \(n) files", false) : ("Writing \(d ?? "a file")", "Wrote \(d ?? "a file")", false)
        case "Grep", "Glob":
            return n > 1 || q == nil ? ("Searching the files", "Searched the files", false) : ("Searching for \(q!)", "Searched for \(q!)", false)
        case "WebSearch":
            return n > 1 || q == nil ? ("Searching the web", "Searched the web", false) : ("Searching the web for \(q!)", "Searched the web for \(q!)", false)
        case "WebFetch":
            return n > 1 ? ("Reading \(n) web pages", "Read \(n) web pages", false) : ("Reading a web page", "Read a web page", false)
        case "Bash":
            guard let d else { return ("Running a command", "Ran a command", false) }
            guard let first = d.first, first.isUppercase, first.isLetter else { return ("Running a command", "Ran a command", true) }
            return (inflect(d, gerund: true), inflect(d, gerund: false), false)
        case "Agent", "Task":
            return ("A helper is on it: \(d ?? "a side task")", "Helper finished: \(d ?? "a side task")", false)
        case "Skill":
            return ("Using the \(d ?? "a") skill", "Used the \(d ?? "a") skill", false)
        case "TodoWrite":
            return ("Updating the plan", "Updated the plan", false)
        case "ToolSearch":
            return ("Loading tools", "Loaded tools", false)
        default:
            break
        }
        let more = n > 1 ? " · \(n)" : ""
        if let w = takes[tool] { return (w.0 + more, w.1 + more, false) }
        // Any other tool: "set post hooks" → "Setting the post hooks" / "Set the post hooks".
        let parts = tool.split(separator: " ").map(String.init)
        guard let verb = parts.first, verbs.contains(verb) else {
            let t = tool.prefix(1).uppercased() + tool.dropFirst()
            return (t + more, t + more, false)
        }
        let rest = parts.dropFirst().joined(separator: " ")
        let object = rest.isEmpty ? "" : " the \(rest)"
        return (inflect(verb.capitalized, gerund: true) + object + more,
                inflect(verb.capitalized, gerund: false) + object + more, false)
    }

    /// Takes' own tools and the browser's, in the user's words.
    private static let takes: [String: (String, String)] = [
        "get session": ("Opening the session", "Opened the session"),
        "get rules": ("Reading your rules", "Read your rules"),
        "get library": ("Opening the library", "Opened the library"),
        "list broll": ("Looking through your b-roll", "Looked through your b-roll"),
        "find words": ("Finding the words in the take", "Found the words in the take"),
        "make image": ("Drawing an image", "Drew an image"),
        "set storyboard": ("Sketching the storyboard", "Sketched the storyboard"),
        "set post": ("Writing the post", "Wrote the post"),
        "create post variants": ("Drafting post versions", "Drafted post versions"),
        "set post hooks": ("Writing hooks", "Wrote hooks"),
        "post history": ("Reading your past posts", "Read your past posts"),
        "get comments": ("Reading the comments", "Read the comments"),
        "next path": ("Picking a file name", "Picked a file name"),
        "computer": ("Working in Chrome", "Worked in Chrome"),
        "navigate": ("Opening a page", "Opened a page"),
        "read page": ("Reading the page", "Read the page"),
        "get page text": ("Reading the page", "Read the page"),
        "javascript tool": ("Running a script on the page", "Ran a script on the page"),
        "tabs context mcp": ("Checking the tabs", "Checked the tabs"),
        "tabs create mcp": ("Opening a tab", "Opened a tab"),
    ]

    private static let verbs: Set<String> = [
        "get", "set", "list", "make", "add", "find", "create", "update", "delete", "read", "search",
        "write", "draw", "send", "import", "export", "render", "check", "save", "move", "remove",
        "open", "start", "stop", "run", "cut", "edit", "mix", "post", "schedule", "fix", "change",
    ]

    private static let irregular: [String: String] = [
        "cut": "cut", "run": "ran", "make": "made", "find": "found", "get": "got", "set": "set",
        "read": "read", "write": "wrote", "build": "built", "put": "put", "send": "sent", "take": "took",
        "draw": "drew", "give": "gave", "see": "saw", "keep": "kept", "split": "split", "do": "did",
        "let": "let", "hit": "hit", "go": "went", "pull": "pulled", "fix": "fixed", "mix": "mixed",
    ]
    private static let doubles: Set<String> = [
        "cut", "run", "get", "set", "put", "stop", "plan", "trim", "drop", "ship", "chop", "skip",
        "tap", "map", "swap", "grab", "scan", "pin", "wrap", "split", "commit", "submit", "hit",
        "let", "dig", "log", "tag", "zip", "begin", "clip", "crop", "flip", "snap", "strip", "prep",
    ]

    /// "Cut the silences" → "Cutting the silences" or "Cut the silences"; "List files" → "Listing
    /// files" or "Listed files". Only the first word changes, and it keeps its capital.
    static func inflect(_ line: String, gerund: Bool) -> String {
        let word = line.prefix { $0.isLetter }
        let rest = line.dropFirst(word.count)
        let w = word.lowercased()
        guard w.count > 1 else { return line }
        var out: String
        if gerund {
            if w.hasSuffix("ie") { out = String(w.dropLast(2)) + "ying" }
            else if w.hasSuffix("e"), !w.hasSuffix("ee"), !w.hasSuffix("ye"), !w.hasSuffix("oe") { out = String(w.dropLast()) + "ing" }
            else if doubles.contains(w) { out = w + String(w.last!) + "ing" }
            else { out = w + "ing" }
        } else if let past = irregular[w] {
            out = past
        } else if w.hasSuffix("e") {
            out = w + "d"
        } else if w.hasSuffix("y"), let c = w.dropLast().last, !"aeiou".contains(c) {
            out = String(w.dropLast()) + "ied"
        } else if doubles.contains(w) {
            out = w + String(w.last!) + "ed"
        } else {
            out = w + "ed"
        }
        if word.first?.isUppercase == true { out = out.prefix(1).uppercased() + out.dropFirst() }
        return out + rest
    }

    /// "12s", "1m 12s".
    static func time(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s"
    }
}
