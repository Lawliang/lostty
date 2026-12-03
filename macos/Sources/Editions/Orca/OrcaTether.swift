#if os(macOS)
import AppKit
import SwiftUI

/// The crew tether, Orca's crew view on the canvas: thin lines from a
/// project's manager card to the cards working its tickets, colored by
/// ticket state, drawn only while one of those cards is hovered or focused.
enum OrcaTether {
    /// A terminal card: where it is and its panes.
    struct Card: Equatable {
        let id: UUID
        let frame: CGRect
        let panes: [UUID]
    }

    /// What a line's color says, most urgent first.
    enum Mark: Int, Comparable {
        case stopped, blocked, working, review

        init?(_ state: CanvasTicket.State) {
            switch state {
            case .working: self = .working
            case .review: self = .review
            case .blocked: self = .blocked
            case .queued, .done: return nil
            }
        }

        static func < (a: Mark, b: Mark) -> Bool { a.rawValue < b.rawValue }

        var color: NSColor {
            switch self {
            case .stopped: OrcaTicketBadges.stoppedColor
            case .blocked: NSColor(CanvasTicket.State.blocked.color)
            case .working: NSColor(CanvasTicket.State.working.color)
            case .review: NSColor(CanvasTicket.State.review.color)
            }
        }
    }

    struct Line: Equatable {
        let from: CGPoint
        let to: CGPoint
        let mark: Mark
    }

    /// The tether shown for card `subject`: its project's, when it's the
    /// manager's card or a card working one of the project's tickets. A
    /// line runs from the manager's card to each other card holding the
    /// agent of a working, review or blocked ticket of the project, in the
    /// most urgent of their marks (`stopped` names silently stopped keys).
    static func lines(
        for subject: UUID, cards: [Card], model: CanvasModel, tickets: [CanvasTicket], stopped: Set<String>
    ) -> [Line] {
        func card(holding pane: UUID) -> Card? { cards.first { $0.panes.contains(pane) } }
        func home(of ticket: CanvasTicket) -> UUID? { ticket.zone.flatMap(model.projectZone) }
        let active = tickets.filter { Mark($0.state) != nil && $0.agentPane != nil }
        guard let subjectCard = cards.first(where: { $0.id == subject }) else { return [] }
        let managed = model.zones.first { zone in
            zone.parent == nil && zone.manager.map(subjectCard.panes.contains) == true
        }?.id
        let worked = active.first { $0.agentPane.map(subjectCard.panes.contains) == true }.flatMap(home)
        guard let project = managed ?? worked, let manager = model.zone(project)?.manager,
              let hub = card(holding: manager) else { return [] }
        var marks: [UUID: Mark] = [:]
        for ticket in active where home(of: ticket) == project {
            guard let pane = ticket.agentPane, let worker = card(holding: pane), worker.id != hub.id,
                  var mark = Mark(ticket.state) else { continue }
            if ticket.state == .working, let key = ticket.key, stopped.contains(key) { mark = .stopped }
            marks[worker.id] = min(marks[worker.id] ?? mark, mark)
        }
        let center = { (frame: CGRect) in CGPoint(x: frame.midX, y: frame.midY) }
        return cards.compactMap { worker in
            marks[worker.id].map { Line(from: center(hub.frame), to: center(worker.frame), mark: $0) }
        }
    }
}

/// Draws the tether in the canvas's document coordinates, under the cards
/// (it lives in the zone labels' layer), as thin on screen at any zoom. It
/// takes no clicks, and is as big as its lines.
final class OrcaTetherView: NSView {
    private var lines: [OrcaTether.Line] = []
    private var width: CGFloat = 1.5

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ lines: [OrcaTether.Line], zoom: CGFloat) {
        let width = 1.5 / max(zoom, 0.05)
        guard lines != self.lines || (!lines.isEmpty && width != self.width) else { return }
        self.lines = lines
        self.width = width
        isHidden = lines.isEmpty
        guard !lines.isEmpty else { return }
        let bounds = lines.reduce(CGRect.null) { box, line in
            box.union(CGRect(origin: line.from, size: .zero)).union(CGRect(origin: line.to, size: .zero))
        }
        frame = bounds.insetBy(dx: -width * 4, dy: -width * 4)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for line in lines {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: line.from.x - frame.minX, y: line.from.y - frame.minY))
            path.line(to: NSPoint(x: line.to.x - frame.minX, y: line.to.y - frame.minY))
            path.lineWidth = width
            path.lineCapStyle = .round
            line.mark.color.withAlphaComponent(0.85).setStroke()
            path.stroke()
        }
    }
}
#endif
