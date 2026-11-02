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
