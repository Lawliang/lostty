#if os(macOS)
import Combine
import Foundation

/// Panes whose agent ended a turn while it held a ticket it never
/// reported (Orca's silent stop), with that ticket's key. The board marks
/// and clears them; the ticket chip, a card's status dot and a zone's
/// rollup read them.
///
///     OrcaSilentStops.shared.$byPane   // [UUID: String], pane → ticket key
@MainActor
final class OrcaSilentStops: ObservableObject {
    static let shared = OrcaSilentStops()

    @Published private(set) var byPane: [UUID: String] = [:]

    func mark(_ pane: UUID, ticket: String) {
        if byPane[pane] != ticket { byPane[pane] = ticket }
    }

    func clear(_ pane: UUID) {
        if byPane[pane] != nil { byPane[pane] = nil }
    }
}
#endif

#if os(macOS)
import Foundation

/// Orca's silent stop on the board: a ticket agent's turn ended, not to
/// ask the owner anything, while it held a working ticket it never
/// reported. Lostty marks it, the manager hears one line, the owner gets a
/// notice; nothing is typed into the agent.
extension OrcaSilentStops {
    /// The ticket newly marked as stopped in `pane`, whose turn just ended
    /// waiting for `wait`; nil when it asks the owner something, holds no
    /// working ticket, or was marked for that ticket already this stop.
    func turnEnded(_ pane: UUID, wait: PaneWait?, tickets: [CanvasTicket]) -> CanvasTicket? {
        guard wait?.asksOwner != true,
              let key = TicketQueue.working(tickets)[pane],
              let ticket = tickets.first(where: { $0.key == key }),
              byPane[pane] != key else { return nil }
        mark(pane, ticket: key)
        return ticket
    }

    /// The marks whose agent works again (`phases`) or whose ticket is no
    /// longer working there (reported, moved or gone) clear. Returns the
    /// panes cleared.
    @discardableResult
    func refresh(tickets: [CanvasTicket], working: (UUID) -> Bool) -> [UUID] {
        let held = TicketQueue.working(tickets)
        let cleared = byPane.compactMap { pane, key in working(pane) || held[pane] != key ? pane : nil }
        for pane in cleared { clear(pane) }
        return cleared
    }

    /// The manager's news: short, pointing at the board.
    static func line(_ key: String, feature: String) -> String {
        "Lostty: \(key) · \(feature) stopped without reporting. Run `lostty +ticket show \(key)`."
    }
}
#endif
