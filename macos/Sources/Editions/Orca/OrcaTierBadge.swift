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

    var word: String {
        switch self {
        case .royal: "Royal: you opened this terminal"
        case .peasant: "Peasant: another terminal opened this one, so it can't open more"
        }
    }
}

/// A card's tier, hung on its top-right corner, tipped: a jewelled crown,
/// or a peasant's hat (`OrcaHats`). Part of the card: it zooms with it.
/// Takes no clicks.
final class OrcaTierBadge: NSView {
    /// The drawings' scale: about 36 points wide.
    static let scale: CGFloat = 0.6

    private weak var card: CardController?
    private var tier: OrcaTier? {
        didSet {
            guard tier != oldValue else { return }
            toolTip = tier?.word
            setAccessibilityLabel(tier?.word)
            showArt()
        }
    }
    private var hat = OrcaHat.straw {
        didSet { if hat != oldValue { showArt() } }
    }
    private var watch: AnyCancellable?
    /// The badge as a picture drawn once: AppKit draws a view only once
    /// it's in view, and a pinch moves the canvas as a picture, so a drawn
    /// badge would come in late after zooming out.
    private let art = CALayer()

    init(card: CardController) {
        self.card = card
        super.init(frame: .zero)
        wantsLayer = true
        // Over the active card's ring (OrcaKinLines.ringDepth).
        layer?.zPosition = OrcaKinLines.ringDepth + 1
        art.contentsGravity = .resizeAspect
        layer?.addSublayer(art)
        setAccessibilityRole(.image)
        watch = SpawnCap.shared.$parents.sink { [weak self] parents in
            DispatchQueue.main.async { self?.refresh(parents) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where it goes on a card of `bounds`: its middle just in from the
    /// top-right corner, so its band or brim rests on it.
    static func frame(in bounds: CGRect) -> CGRect {
        let side = 60 * scale * 1.5
        let middle = CGPoint(x: bounds.maxX + OrcaBadgeArt.perch.x * scale, y: OrcaBadgeArt.perch.y * scale)
        return CGRect(x: middle.x - side / 2, y: middle.y - side / 2, width: side, height: side)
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
        let panes = card?.surfaceTree.map(\.id) ?? []
        tier = card.map { _ in OrcaTier.of(panes, parents: parents) }
        if let helper = panes.first(where: { parents[$0.uuidString] != nil }) {
            hat = OrcaHats.shared.hat(for: helper.uuidString)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        art.frame = bounds
        CATransaction.commit()
    }

    private func showArt() {
        art.contents = tier.map { Self.picture($0, hat: $0 == .peasant ? hat : .straw) }
    }

    /// Pictures already drawn, by tier and hat.
    private static var pictures: [String: CGImage] = [:]
    /// Pixels per point: sharp up to the canvas's closest zoom on a Retina
    /// screen.
    private static let pixels: CGFloat = 2 * CanvasZoom.maximum

    private static func picture(_ tier: OrcaTier, hat: OrcaHat) -> CGImage? {
        let key = "\(tier)-\(hat)"
        if let picture = pictures[key] { return picture }
        let side = frame(in: .zero).width
        let pixelSide = Int((side * pixels).rounded(.up))
        guard let context = CGContext(
            data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // y down, like the drawings.
        context.translateBy(x: 0, y: CGFloat(pixelSide))
        context.scaleBy(x: pixels, y: -pixels)
        context.translateBy(x: side / 2, y: side / 2)
        context.rotate(by: OrcaBadgeArt.tilt * .pi / 180)
        context.scaleBy(x: scale, y: scale)
        // A shadow's offset and blur are in pixels, y up.
        context.setShadow(offset: CGSize(width: 0, height: -2 * pixels), blur: 4 * pixels,
                          color: NSColor.black.withAlphaComponent(0.6).cgColor)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        OrcaBadgeArt.draw(tier, hat: hat)
        NSGraphicsContext.restoreGraphicsState()
        context.endTransparencyLayer()
        let picture = context.makeImage()
        pictures[key] = picture
        return picture
    }
}
#endif
