import Foundation

/// A board opts in by declaring its hosts and the contexts in which they coexist.
struct BoardRouting {
    let hosts: [String]
    let contexts: [Set<String>]
    var homes: [String: String]
    let eligible: [String: Set<String>]
    /// Alternate homes are used only when the primary home is inactive.
    var alternateHomes: [String: String] = [:]
    var pinned: Set<String> = []
    var fillEligible: [String: Set<String>] = [:]
    var defaultFill: [String: String] = [:]

    func home(of id: String, in active: Set<String>) -> String? {
        if let home = homes[id], active.contains(home) { return home }
        return alternateHomes[id].flatMap { active.contains($0) ? $0 : nil }
    }

    static let start = BoardRouting(
        hosts: ["middle", "foot"], contexts: [["middle", "foot"]],
        homes: ["start.hero": "middle", "start.actions": "middle", "start.continue": "middle"],
        eligible: ["start.hero": ["middle", "foot"], "start.actions": ["middle", "foot"],
                   "start.continue": ["middle", "foot"]])

    enum Fill: Equatable, Sendable {
        case natural
        case section(String)

        var id: String? {
            if case .section(let id) = self { return id }
            return nil
        }
    }

    /// Resolve once from the whole board's offer. The host reads its children from this value.
    func resolve(board: String, offered: [String], active: Set<String>, layout: BoardLayoutOverride?) -> BoardPlan {
        let order = layout?.order ?? offered
        let visible = Set(offered).intersection(Set(order).union(pinned))
        var owners: [String: String] = [:]
        var children: [String: [String]] = [:]
        var fallbacks: [String: String] = [:]
        for host in hosts {
            for id in layout?.regions[host] ?? [] where visible.contains(id) {
                if active.contains(host) {
                    owners[id] = host
                    children[host, default: []].append(id)
                } else {
                    fallbacks[id] = "\(host) is inactive."
                }
            }
        }
        for id in order + offered.filter({ !order.contains($0) }) where visible.contains(id) && owners[id] == nil {
            guard let home = home(of: id, in: active) else {
                let reason = "There is no active default host."
                fallbacks[id] = fallbacks[id].map { $0 + " " + reason } ?? reason
                continue
            }
            owners[id] = home
            children[home, default: []].append(id)
        }
        var fillers: [String: String] = [:]
        var warnings: [String] = []
        for host in hosts where active.contains(host) {
            let defaultID = defaultFill[host]
            let override = layout?.fills[host]
            let requested = override == nil ? defaultID : override?.id
            if let requested, owners[requested] == host { fillers[host] = requested }
            if let id = override?.id, owners[id] != host {
                fallbacks[id] = "\(id) is unavailable to fill \(host)."
            }
            if override == nil, let defaultID, owners[defaultID] != host, children[host] != nil {
                warnings.append("\(defaultID) fills the region \(host); without it the room it had stays empty.")
            }
        }
        return BoardPlan(board: board, offered: offered, active: active, children: children, owners: owners, fillers: fillers,
                         fallbacks: fallbacks, warnings: warnings, known: Set(homes.keys), rulesOff: layout?.rulesOff ?? [])
    }
}

struct BoardPlan: Codable, Equatable, Sendable {
    let board: String
    let offered: [String]
    let active: Set<String>
    let children: [String: [String]]
    let owners: [String: String]
    let fillers: [String: String]
    let fallbacks: [String: String]
    let warnings: [String]
    let known: Set<String>
    let rulesOff: Set<String>

    func chrome(in host: String?) -> BoardLayoutOverride {
        let residents = host.flatMap { children[$0] } ?? []
        return BoardLayoutOverride(hidden: known.subtracting(residents), rulesOff: rulesOff)
    }
}

extension BoardRouting {
    static let chat = BoardRouting(
        hosts: ["header", "viewport", "messages", "tray", "composer"],
        contexts: [["header", "viewport", "messages", "tray", "composer"]],
        homes: ["chat.header": "header", "chat.transcript": "viewport", "chat.empty": "messages",
                "chat.rows": "messages", "chat.composer": "composer",
                "chat.jobs": "tray", "chat.commands": "tray", "chat.queued": "tray"],
        eligible: Dictionary(uniqueKeysWithValues: ChatSections.movable.map { ($0, ["header", "tray"]) }),
        pinned: ["chat.transcript", "chat.composer", "chat.rows"], defaultFill: ["viewport": "chat.transcript"])

    /// The old panel had one order. Only the header could cross the transcript in that order.
    static func chatPlan(offered: [String], layout: BoardLayoutOverride?) -> BoardPlan {
        let declared = layout?.order
        let hidden = layout?.hidden ?? []
        let transcriptHidden = hidden.contains("chat.transcript")
        let composerHidden = hidden.contains("chat.composer")
        let claims = Set(layout?.regions.values.flatMap { $0 } ?? [])
        var effectiveOffer = offered
        if transcriptHidden { effectiveOffer.removeAll { $0 == "chat.empty" || $0 == "chat.rows" } }
        if composerHidden {
            effectiveOffer.removeAll { ChatSections.accessories.contains($0) && !claims.contains($0) }
        }
        var routing = Self.chat
        if let declared, !claims.contains("chat.header"),
           let header = declared.firstIndex(of: "chat.header"), let transcript = declared.firstIndex(of: "chat.transcript"),
           header > transcript {
            routing.homes["chat.header"] = "tray"
        }
        let active = Set(routing.hosts)
        let plan = routing.resolve(board: "chat", offered: effectiveOffer, active: active, layout: layout)
        var fallbacks = plan.fallbacks
        if transcriptHidden { fallbacks["chat.transcript"] = "The viewport stays in place. Its messages are hidden." }
        if composerHidden { fallbacks["chat.composer"] = "The message field stays in place. Accessories without a route are hidden." }
        if let declared {
            let fixed = ["chat.transcript", "chat.composer"].filter { declared.contains($0) }
            if declared.filter(fixed.contains) != fixed { fallbacks["chat.composer"] = "The native editor stays below the transcript." }
            if let rows = declared.firstIndex(of: "chat.rows"), let transcript = declared.firstIndex(of: "chat.transcript"),
               rows < transcript { fallbacks["chat.rows"] = "The rows stay inside the native transcript." }
        }
        return BoardPlan(board: plan.board, offered: plan.offered, active: plan.active, children: plan.children,
                         owners: plan.owners, fillers: plan.fillers, fallbacks: fallbacks, warnings: plan.warnings,
                         known: plan.known, rulesOff: plan.rulesOff)
    }
}
