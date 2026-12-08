#if os(macOS)
import AppKit
import Combine

/// Orca: a line from each royal card to every peasant card it opened
/// (SpawnCap), so you see who works for whom. It leaves the side of the
/// royal card facing the helper, in the colour of the royal card's zone,
/// and fades toward the helper (into the helper's zone colour when that
/// differs). Faint at rest; while you're in the royal card or one of its
/// helpers it lights up and a short pulse runs along it.
///
/// Also the active card's border: a thin ring just outside the focused
/// card, in its zone's colour, which a line to or from it meets.
///
/// One small layer per line in the canvas document behind the cards, so a
/// card moving redraws only its own lines and the compositor zooms them.
final class OrcaKinLines: NSView {
    /// From a card's edge to its ring, on screen.
    /// The active ring's depth on its card's layer: over the card's own
    /// views, under its tier badge.
    static let ringDepth: CGFloat = 999
    static let ringGap: CGFloat = 3
    /// The helper's end, lit and at rest.
    static let fadeLit: CGFloat = 0.3
    static let fadeRest: CGFloat = 0.1
    static let restOpacity: Float = 0.5
    /// Outside any zone.
    /// The focused card's border: a faint off-white, whatever its zone.
    static let ringColor = LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupText).withAlphaComponent(0.25)
    static let noZone = NSColor(srgbRed: 0.6, green: 0.6, blue: 0.62, alpha: 1)

    weak var canvas: CanvasController?

    private var lines: [UUID: Line] = [:]
    private let ring: CAShapeLayer = {
        let ring = CAShapeLayer()
        ring.fillColor = nil
        ring.isHidden = true
        return ring
    }()
    private var lit: Set<UUID> = []
    private var pending = false
    private var watch: AnyCancellable?
    private var moves: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        watch = SpawnCap.shared.$parents.sink { [weak self] _ in self?.refresh() }
        // A card moved or resized.
        moves = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let card = note.object as? CardView, card.superview === self.superview else { return }
                self.refresh()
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

    /// Something changed (cards, focus, zones, zoom): lay the lines out
    /// again once this turn of the run loop is done.
    func refresh() {
        guard !pending, superview != nil else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending = false
            layOut()
        }
    }

    /// A dragged card moved: follow it in this frame.
    func refreshNow() {
        pending = false
        layOut()
    }

    // MARK: Links

    struct Link: Equatable {
        var parent: UUID, child: UUID
        var from: CGRect, to: CGRect
    }

    /// Each link, parent card first, as the cards stand.
    static func links(_ cards: [(id: UUID, panes: [UUID], frame: CGRect)], parents: [String: String]) -> [Link] {
        var cardOf: [String: (id: UUID, frame: CGRect)] = [:]
        for card in cards { for pane in card.panes { cardOf[pane.uuidString] = (card.id, card.frame) } }
        return cards.compactMap { child in
            guard let pane = child.panes.lazy.compactMap({ parents[$0.uuidString] }).first,
                  let parent = cardOf[pane], parent.id != child.id else { return nil }
            return Link(parent: parent.id, child: child.id, from: parent.frame, to: child.frame)
        }
    }

    /// Where a line from `from` to `to` leaves and lands: the middles of the
    /// sides that face each other, `out` past the parent's edge, with the
    /// way each side faces.
    struct Ends {
        var start: CGPoint, end: CGPoint
        var startFacing: CGVector, endFacing: CGVector
    }

    static func ends(from: CGRect, to: CGRect, out: CGFloat, in inset: CGFloat = 0) -> Ends {
        let dx = to.midX - from.midX, dy = to.midY - from.midY
        if abs(dx) / (from.width + to.width) >= abs(dy) / (from.height + to.height) {
            let right: CGFloat = dx >= 0 ? 1 : -1
            return Ends(start: CGPoint(x: right > 0 ? from.maxX + out : from.minX - out, y: from.midY),
                        end: CGPoint(x: right > 0 ? to.minX - inset : to.maxX + inset, y: to.midY),
                        startFacing: CGVector(dx: right, dy: 0), endFacing: CGVector(dx: -right, dy: 0))
        }
        let down: CGFloat = dy >= 0 ? 1 : -1
        return Ends(start: CGPoint(x: from.midX, y: down > 0 ? from.maxY + out : from.minY - out),
                    end: CGPoint(x: to.midX, y: down > 0 ? to.minY - inset : to.maxY + inset),
                    startFacing: CGVector(dx: 0, dy: down), endFacing: CGVector(dx: 0, dy: -down))
    }

    static func curve(from: CGRect, to: CGRect, out: CGFloat, in inset: CGFloat) -> CGPath {
        let e = ends(from: from, to: to, out: out, in: inset)
        let reach = max(28, max(abs(e.end.x - e.start.x), abs(e.end.y - e.start.y)) * 0.5)
        let path = CGMutablePath()
        path.move(to: e.start)
        path.addCurve(to: e.end,
                      control1: CGPoint(x: e.start.x + e.startFacing.dx * reach, y: e.start.y + e.startFacing.dy * reach),
                      control2: CGPoint(x: e.end.x + e.endFacing.dx * reach, y: e.end.y + e.endFacing.dy * reach))
        return path
    }

    // MARK: Layers

    private final class Line {
        let fade = CAGradientLayer()
        let mask = CAShapeLayer()
        let pulse = CAShapeLayer()
        var key: [CGFloat] = []

        init(in host: CALayer) {
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            mask.lineCap = .round
            fade.mask = mask
            pulse.fillColor = nil
            pulse.lineCap = .round
            pulse.isHidden = true
            host.addSublayer(fade)
            host.addSublayer(pulse)
        }

        func remove() {
            fade.removeFromSuperlayer()
            pulse.removeFromSuperlayer()
        }
    }

    private func layOut() {
        guard let canvas, let host = layer else { return }
        let zoom = CanvasSelectionRing.shownZoom(of: self)
        let width = CanvasSelectionRing.width / zoom
        let gap = Self.ringGap / zoom
        let cards = canvas.cards.compactMap { card in
            canvas.model.card(card.id).map { (id: card.id, panes: card.surfaceTree.map(\.id), frame: $0.frame) }
        }
        let links = Self.links(cards, parents: SpawnCap.shared.parents)
        let focused = canvas.focusedCard?.id
        let lord: UUID? = focused.flatMap { focused in
            links.first { link in link.parent == focused || link.child == focused }?.parent
        }
        let nowLit = Set(links.filter { link in link.parent == lord }.map { link in link.child })
        let model = canvas.model
        func color(_ frame: CGRect) -> NSColor {
            model.zone(for: frame).flatMap { model.zone($0) }?.color.tint ?? Self.noZone
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let active = focused.flatMap { id in cards.first { $0.id == id } }
        layOutRing(on: focused.flatMap { canvas.view($0) as? CardView }, color: active.map { _ in Self.ringColor },
                   width: width, gap: gap)
        for child in Set(lines.keys).subtracting(links.map(\.child)) {
            lines.removeValue(forKey: child)?.remove()
        }
        for link in links {
            let line = lines[link.child] ?? {
                let made = Line(in: host)
                lines[link.child] = made
                return made
            }()
            let isLit = nowLit.contains(link.child)
            let out = link.parent == focused ? gap : 0
            let inset = link.child == focused ? gap : 0
            let from = color(link.from), to = color(link.to)
            let shades: [CGFloat] = [from, to].flatMap { shade in [shade.redComponent, shade.greenComponent, shade.blueComponent] }
            let key: [CGFloat] = [link.from.minX, link.from.minY, link.from.width, link.from.height,
                                  link.to.minX, link.to.minY, link.to.width, link.to.height, width, isLit ? 1 : 0, out, inset] + shades
            guard key != line.key else { continue }
            line.key = key
            let path = Self.curve(from: link.from, to: link.to, out: out, in: inset)
            let box = path.boundingBoxOfPath.insetBy(dx: -width * 2, dy: -width * 2)
            var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
            line.fade.frame = box
            line.mask.frame = CGRect(origin: .zero, size: box.size)
            line.mask.path = path.copy(using: &shift)
            line.mask.lineWidth = width
            let ends = Self.ends(from: link.from, to: link.to, out: out, in: inset)
            line.fade.startPoint = CGPoint(x: (ends.start.x - box.minX) / box.width, y: (ends.start.y - box.minY) / box.height)
            line.fade.endPoint = CGPoint(x: (ends.end.x - box.minX) / box.width, y: (ends.end.y - box.minY) / box.height)
            line.fade.colors = [from.cgColor, to.withAlphaComponent(isLit ? Self.fadeLit : Self.fadeRest).cgColor]
            line.fade.opacity = isLit ? 1 : Self.restOpacity
            line.pulse.frame = box
            line.pulse.path = line.mask.path
            line.pulse.lineWidth = width * 1.6
            line.pulse.strokeColor = from.withAlphaComponent(0.7).cgColor
            line.pulse.lineDashPattern = [NSNumber(value: Double(width * 2)), NSNumber(value: Double(width * 18))]
        }
        CATransaction.commit()

        let started = nowLit.subtracting(lit)
        lit = nowLit
        for child in started { lines[child].map(pulseOnce) }
    }

    /// The focused card's border, off-white, as wide as a line leaving it. A layer of the card's own, so it's
    /// over the cards behind it and moves with it in a drag.
    private func layOutRing(on card: CardView?, color: NSColor?, width: CGFloat, gap: CGFloat) {
        guard let card, let color, let layer = card.layer else {
            ring.isHidden = true
            return
        }
        if ring.superlayer !== layer {
            ring.removeFromSuperlayer()
            ring.zPosition = Self.ringDepth
            layer.addSublayer(ring)
        }
        let radius = CardView.cornerRadius + gap
        ring.isHidden = false
        ring.path = CGPath(roundedRect: card.bounds.insetBy(dx: -gap, dy: -gap), cornerWidth: radius, cornerHeight: radius,
                           transform: nil)
        ring.lineWidth = width
        ring.strokeColor = color.cgColor
    }

    /// A short run of dots from the royal card toward the helper, twice,
    /// when the family lights up; then nothing moves.
    private func pulseOnce(_ line: Line) {
        let dash = line.pulse.lineDashPattern?.reduce(0) { $0 + $1.doubleValue } ?? 20
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak line] in line?.pulse.isHidden = true }
        line.pulse.isHidden = false
        let run = CABasicAnimation(keyPath: "lineDashPhase")
        run.fromValue = 0
        run.toValue = -dash
        run.duration = 1.4
        run.repeatCount = 2
        line.pulse.add(run, forKey: "pulse")
        CATransaction.commit()
    }
}
#endif
