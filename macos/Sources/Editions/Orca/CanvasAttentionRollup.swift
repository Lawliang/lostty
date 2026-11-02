#if os(macOS)
import Foundation

extension AgentAttention {
    /// Orca's words for it (`AgentStateDot`), for a dot's help and the
    /// command palette.
    var word: String {
        switch self {
        case .needsPermission: "Needs permission"
        case .failed: "Failed"
        case .needsYou: "Needs you"
        case .working: "Working"
        case .quiet: "No recent update"
        case .done: "Done"
        }
    }

    /// What the owner has to do something about: what Jump visits.
    var needsOwner: Bool { self >= .needsYou }

    /// Each pane's attention with the silent stops in: a pane whose agent
    /// stopped holding a ticket it never reported needs you, however it
    /// looks otherwise.
    static func effective(_ byPane: [UUID: AgentAttention], silentStops: some Sequence<UUID>) -> [UUID: AgentAttention] {
        var result = byPane
        for pane in silentStops { result[pane] = max(result[pane] ?? .needsYou, .needsYou) }
        return result
    }
}

/// A zone's agents at a glance: the most urgent one's attention, and how
/// many need what, in Orca's order: "1 needs permission · 2 need you · 3 working".
struct AttentionRollup: Equatable {
    /// Orca's rollup order, most urgent first. A quiet light counts as
    /// working: it never counts as done.
    enum Bucket: CaseIterable {
        case permission, failed, needsYou, working, done

        init(_ attention: AgentAttention) {
            switch attention {
            case .needsPermission: self = .permission
            case .failed: self = .failed
            case .needsYou: self = .needsYou
            case .working, .quiet: self = .working
            case .done: self = .done
            }
        }

        func words(_ count: Int) -> String {
            let one = count == 1
            return switch self {
            case .permission: "\(count) \(one ? "needs" : "need") permission"
            case .failed: "\(count) failed"
            case .needsYou: "\(count) \(one ? "needs" : "need") you"
            case .working: "\(count) working"
            case .done: "\(count) done"
            }
        }
    }

    let top: AgentAttention
    let counts: [Bucket: Int]

    /// Nil when none of `panes` runs an agent.
    init?(_ panes: some Sequence<AgentAttention>) {
        let panes = Array(panes)
        guard let top = AgentAttention.rollup(panes) else { return nil }
        self.top = top
        counts = panes.reduce(into: [:]) { $0[Bucket($1), default: 0] += 1 }
    }

    /// The counts, most urgent first; done only when nothing else is.
    var label: String {
        let open = Bucket.allCases.filter { $0 != .done }.compactMap { bucket in
            counts[bucket].map { bucket.words($0) }
        }
        if !open.isEmpty { return open.joined(separator: " · ") }
        return counts[.done].map { Bucket.done.words($0) } ?? ""
    }
}

extension CanvasModel {
    /// Each zone's rollup of the agents in it: a domain's own panes, a
    /// project's with its domains'. Zones with no agent have none.
    func attentionRollups(_ attention: [UUID: AgentAttention], paneZones: [UUID: UUID]) -> [UUID: AttentionRollup] {
        var byZone: [UUID: [AgentAttention]] = [:]
        for (pane, zone) in paneZones {
            guard let state = attention[pane] else { continue }
            byZone[zone, default: []].append(state)
            if let project = self.zone(zone)?.parent { byZone[project, default: []].append(state) }
        }
        return byZone.compactMapValues { AttentionRollup($0) }
    }
}

/// Jump to What Needs You's order: needs permission first, then failed,
/// then the rest that need you, each oldest wait first.
struct AttentionTriage: Equatable {
    /// When each pane began needing you. A pane that stops needing you
    /// and needs you again goes to the back.
    private(set) var since: [UUID: Date] = [:]

    mutating func update(_ attention: [UUID: AgentAttention], now: Date) {
        since = since.filter { attention[$0.key]?.needsOwner == true }
        for (pane, state) in attention where state.needsOwner && since[pane] == nil { since[pane] = now }
    }

    /// The panes of `panes` that need you, in the order Jump visits them.
    func order(_ attention: [UUID: AgentAttention], among panes: Set<UUID>) -> [UUID] {
        since.keys.filter { panes.contains($0) && attention[$0]?.needsOwner == true }.sorted { a, b in
            let (x, y) = (attention[a]!, attention[b]!)
            if x != y { return x > y }
            return (since[a]!, a.uuidString) < (since[b]!, b.uuidString)
        }
    }

    /// The pane to jump to after `current`: the next in `order`, round and
    /// round; the first when `current` isn't in it.
    static func next(after current: UUID?, in order: [UUID]) -> UUID? {
        guard let first = order.first else { return nil }
        guard let current, let index = order.firstIndex(of: current) else { return first }
        return order[(index + 1) % order.count]
    }
}

/// A terminal's row in the command palette: what its agent needs, its
/// zone, then what the row said before (its folder).
enum AttentionPaletteRow {
    static func subtitle(attention: AgentAttention?, zone: String?, folder: String?) -> String? {
        let parts = [attention?.word, zone, folder].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
