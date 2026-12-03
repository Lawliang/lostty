#if os(macOS)
import AppKit
import Combine

/// Orca: a dashed gold line from each royal card's crown to the tools of
/// every peasant card it opened (SpawnCap), so you see who works for whom.
/// In the canvas document over the cards, as a new card opens right
/// beside the one that asked and would hide a line behind it; it moves
/// and zooms with them, and takes no clicks.
final class OrcaKinLines: NSView {
    static let width: CGFloat = 2
    /// How far short of each badge's middle the line stops.
    static let gap: CGFloat = 20
    static let dash: [CGFloat] = [6, 5]
    static let color = NSColor(srgbRed: 0.97, green: 0.76, blue: 0.22, alpha: 0.55)

    private var watch: AnyCancellable?
    private var moves: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        watch = SpawnCap.shared.$parents.sink { [weak self] _ in
            DispatchQueue.main.async { self?.needsDisplay = true }
        }
        // A card moved, resized, or came or went: draw again.
        moves = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let card = note.object as? CardView, card.superview === self.superview else { return }
                self.needsDisplay = true
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        if let moves { NotificationCenter.default.removeObserver(moves) }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Each link, parent card first, as the cards stand.
    static func links(_ cards: [(id: UUID, panes: [UUID], frame: CGRect)], parents: [String: String])
        -> [(from: CGRect, to: CGRect)] {
        var cardOf: [String: CGRect] = [:]
        for card in cards { for pane in card.panes { cardOf[pane.uuidString] = card.frame } }
        return cards.compactMap { child in
            guard let parent = child.panes.lazy.compactMap({ parents[$0.uuidString] }).first,
                  let from = cardOf[parent], from != child.frame else { return nil }
            return (from, child.frame)
        }
    }

    /// The badge's middle on a card at `frame`, in document points.
    static func anchor(_ frame: CGRect) -> CGPoint {
        let badge = OrcaTierBadge.frame(in: CGRect(origin: .zero, size: frame.size))
        return CGPoint(x: frame.minX + badge.midX, y: frame.minY + badge.midY)
    }

    /// `gap` from `point` toward `target`.
    static func toward(_ target: CGPoint, from point: CGPoint) -> CGPoint {
        let length = hypot(target.x - point.x, target.y - point.y)
        guard length > gap * 2 else { return point }
        return CGPoint(x: point.x + (target.x - point.x) / length * gap, y: point.y + (target.y - point.y) / length * gap)
    }

    override func draw(_ dirtyRect: NSRect) {
        let cards = (superview?.subviews ?? []).compactMap { $0 as? CardView }
            .map { (id: $0.card.id, panes: $0.card.surfaceTree.map(\.id), frame: $0.frame) }
        let links = Self.links(cards, parents: SpawnCap.shared.parents)
        guard !links.isEmpty else { return }
        let path = NSBezierPath()
        for link in links {
            let from = Self.anchor(link.from), to = Self.anchor(link.to)
            let lift = min(140, hypot(to.x - from.x, to.y - from.y) * 0.3)
            let control = CGPoint(x: (from.x + to.x) / 2, y: min(from.y, to.y) - lift)
            let start = Self.toward(control, from: from), end = Self.toward(control, from: to)
            path.move(to: start)
            path.curve(to: end, controlPoint1: control, controlPoint2: control)
        }
        path.lineWidth = Self.width
        path.lineCapStyle = .round
        path.setLineDash(Self.dash, count: Self.dash.count, phase: 0)
        Self.color.setStroke()
        path.stroke()
    }
}
#endif
