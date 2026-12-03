#if os(macOS)
import AppKit
import Combine

/// Orca: a terminal's tier. A royal one the owner opened (⌘T, ⌘N, a new
/// card); a peasant one another terminal opened (`lostty +open-terminal`,
/// a race), which can't open more (SpawnCap).
enum OrcaTier: Equatable {
    case royal, peasant

    /// A card's tier: peasant when any of its panes was opened for
    /// another terminal.
    static func of(_ panes: [UUID], parents: [String: String]) -> OrcaTier {
        panes.contains { parents[$0.uuidString] != nil } ? .peasant : .royal
    }

    var symbol: String {
        switch self {
        case .royal: "crown.fill" // drawn by OrcaTierBadge.crown()
        case .peasant: "wrench.and.screwdriver.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .royal: NSColor(srgbRed: 0.97, green: 0.76, blue: 0.22, alpha: 1)
        case .peasant: NSColor(srgbRed: 0.66, green: 0.61, blue: 0.54, alpha: 1)
        }
    }

    var word: String {
        switch self {
        case .royal: "Royal: you opened this terminal"
        case .peasant: "Peasant: another terminal opened this one, so it can't open more"
        }
    }
}

/// A card's tier, hanging off its top-right corner, tilted: a gold crown
/// or crossed tools. Part of the card: it zooms with it. Takes no clicks.
final class OrcaTierBadge: NSView {
    static let size: CGFloat = 30
    /// How far it tilts, in degrees: toward the corner.
    static let tilt: CGFloat = 18

    private weak var card: CardController?
    private var tier: OrcaTier? {
        didSet {
            guard tier != oldValue else { return }
            toolTip = tier?.word
            setAccessibilityLabel(tier?.word)
            needsDisplay = true
        }
    }
    private var watch: AnyCancellable?

    init(card: CardController) {
        self.card = card
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        watch = SpawnCap.shared.$parents.sink { [weak self] parents in
            DispatchQueue.main.async { self?.refresh(parents) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where it goes on a card of `bounds`: its middle a little in from
    /// the top-right corner, half over the edge.
    static func frame(in bounds: CGRect) -> CGRect {
        let side = size * 1.4
        return CGRect(x: bounds.maxX - side * 0.45, y: -side * 0.58, width: side, height: side)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// The panes changed: a split or a new pane can change the tier.
    func refresh() {
        refresh(SpawnCap.shared.parents)
    }

    private func refresh(_ parents: [String: String]) {
        tier = card.map { OrcaTier.of($0.surfaceTree.map(\.id), parents: parents) }
    }

    /// The royal crown: five points with a ball on three, over a band,
    /// about 30 wide round its middle.
    static func crown() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: -11, y: 6))
        for point in [(-13, -6), (-5, 0), (0, -9), (5, 0), (13, -6), (11, 6)] {
            path.line(to: CGPoint(x: point.0, y: point.1))
        }
        path.close()
        path.append(NSBezierPath(roundedRect: CGRect(x: -11, y: 7, width: 22, height: 3.5), xRadius: 1.2, yRadius: 1.2))
        for ball in [CGPoint(x: -13, y: -7), CGPoint(x: 0, y: -10), CGPoint(x: 13, y: -7)] {
            path.append(NSBezierPath(ovalIn: CGRect(x: ball.x - 2, y: ball.y - 2, width: 4, height: 4)))
        }
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tier else { return }
        let glyph = bounds.width / 1.4
        if tier == .royal, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.rotate(by: Self.tilt * .pi / 180)
            context.scaleBy(x: glyph / 28, y: glyph / 28)
            context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: NSColor.black.withAlphaComponent(0.55).cgColor)
            tier.color.setFill()
            Self.crown().fill()
            context.restoreGState()
            return
        }
        let config = NSImage.SymbolConfiguration(pointSize: glyph, weight: .semibold)
            .applying(.init(paletteColors: [tier.color]))
        guard let image = NSImage(systemSymbolName: tier.symbol, accessibilityDescription: tier.word)?
            .withSymbolConfiguration(config), let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: Self.tilt * .pi / 180)
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        let size = image.size
        image.draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        context.restoreGState()
    }
}
#endif
