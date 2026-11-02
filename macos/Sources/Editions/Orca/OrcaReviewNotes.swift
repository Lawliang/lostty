#if os(macOS)
import Foundation

/// The owner's note on one line of a diff. `line` is the line's number in
/// the file as it is now; a removed line takes the number of the line now
/// in its place.
struct OrcaReviewNote: Codable, Equatable, Identifiable {
    var id = UUID()
    var path: String
    var line: Int
    var text: String

    /// Orca's diff note, word for word (`diff-comments-format.ts`): the
    /// comment on one line, quoted, with backslashes, quotes, returns and
    /// newlines escaped.
    var formatted: String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "File: \(path)\nLine: \(line)\nUser comment: \"\(escaped)\""
    }
}

/// A diff card's notes, kept until an agent took them. A send holds the
/// notes it carries; only a confirmed delivery lets them go, so a note
/// added while one is on its way stays.
struct OrcaReviewNotes: Codable, Equatable {
    private(set) var notes: [OrcaReviewNote] = []
    /// The notes a send carries now; none while nothing is on its way.
    private(set) var sending: Set<UUID> = []

    private enum CodingKeys: String, CodingKey { case notes }

    init(_ notes: [OrcaReviewNote] = []) {
        self.notes = notes
    }

    var isSending: Bool { !sending.isEmpty }

    /// Every note as the agent reads it, in order, a blank line between.
    static func message(_ notes: [OrcaReviewNote]) -> String {
        notes.map(\.formatted).joined(separator: "\n\n")
    }

    mutating func add(path: String, line: Int, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        notes.append(OrcaReviewNote(path: path, line: line, text: text))
    }

    /// A note on its way stays until its send ends.
    mutating func remove(_ id: UUID) {
        guard !sending.contains(id) else { return }
        notes.removeAll { $0.id == id }
    }

    /// Holds every note for one send and gives its message; nil while a
    /// send is on its way or there's nothing to send.
    mutating func beginSend() -> String? {
        guard sending.isEmpty, !notes.isEmpty else { return nil }
        sending = Set(notes.map(\.id))
        return Self.message(notes)
    }

    /// The send ended: delivered, its notes go; otherwise they all stay.
    mutating func endSend(delivered: Bool) {
        if delivered { notes.removeAll { sending.contains($0.id) } }
        sending = []
    }
}

/// Where a diff card's notes chip was let go on the canvas.
enum OrcaNotesDrop: Equatable {
    /// On terminal card `card`: its agent gets the notes.
    case terminal(UUID)
    /// On the canvas between the cards: a new Claude gets them.
    case canvas
    /// On some other card, or off the canvas: nothing happens.
    case nowhere

    /// The front-most card at `point` (cards back to front) decides; with
    /// none there, the canvas, while `point` is in view.
    static func target(
        at point: CGPoint, cards: [(id: UUID, frame: CGRect)], terminals: Set<UUID>, visible: CGRect
    ) -> OrcaNotesDrop {
        guard visible.contains(point) else { return .nowhere }
        guard let card = cards.last(where: { $0.frame.contains(point) }) else { return .canvas }
        return terminals.contains(card.id) ? .terminal(card.id) : .nowhere
    }
}
#endif
