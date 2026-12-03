#if os(macOS)
import AppKit
import Combine
import SwiftUI

extension AgentAttention {
    /// Orca's colors (Tailwind's 500s): orange asks permission, red
    /// failed, amber needs you, yellow works, emerald done.
    var color: NSColor {
        switch self {
        case .needsPermission: Self.rgb(0xF9, 0x73, 0x16)
        case .failed: Self.rgb(0xEF, 0x44, 0x44)
        case .needsYou: Self.rgb(0xF5, 0x9E, 0x0B)
        case .working, .quiet: Self.rgb(0xEA, 0xB3, 0x08)
        case .done: Self.rgb(0x10, 0xB9, 0x81)
        }
    }

    /// The dot in `rect`: filled when it's an outcome; a ring while it
    /// works, dashed and faint when nothing was heard lately; a white
    /// center on a permission ask, to tell it from amber at a glance.
    func drawDot(in rect: CGRect) {
        let line = max(1.2, rect.width * 0.2)
        switch self {
        case .working, .quiet:
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: line / 2, dy: line / 2))
            ring.lineWidth = line
            if case .quiet = self {
                ring.setLineDash([line, line], count: 2, phase: 0)
                color.withAlphaComponent(0.6).setStroke()
            } else {
                color.setStroke()
            }
            ring.stroke()
        default:
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            if self == .needsPermission {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.34, dy: rect.height * 0.34)).fill()
            }
        }
    }

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
    }
}

/// A card's status dot at the right end of its title bar, clear of the
/// title: the most urgent of its panes' agents. As big on screen zoomed out as at
/// 100%, so a zoomed-out canvas still says which card needs you. Its own
/// view, so other title bar items can sit beside it; takes no clicks.
final class OrcaCardDot: NSView {
    static let diameter: CGFloat = 8
    /// From the title bar's trailing edge, as the window buttons are from
    /// its leading one.
    static let inset: CGFloat = CardWindowButtons.inset

    private weak var card: CardController?
    private var attention: AgentAttention? {
        didSet {
            guard attention != oldValue else { return }
            isHidden = attention == nil
            toolTip = attention?.word
            setAccessibilityLabel(attention?.word)
            needsDisplay = true
        }
    }
    private var watch: AnyCancellable?
    private var zoom: NSObjectProtocol?
    private var shownZoom: CGFloat = 1

    init(card: CardController) {
        self.card = card
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityRole(.image)
        watch = CanvasAttention.shared.$byPane.sink { [weak self] _ in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where it goes in a title bar of `bounds`, at the canvas's zoom.
    static func frame(in bounds: CGRect, zoom: CGFloat) -> CGRect {
        let size = diameter * CanvasZoomCompensation.scale(zoom: zoom)
        return CGRect(x: bounds.maxX - inset - size, y: max(1, (bounds.height - size) / 2), width: size, height: size)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let zoom { NotificationCenter.default.removeObserver(zoom) }
        zoom = nil
        guard let scroll = enclosingScrollView else { return }
        // A zoom changes the clip view's bounds, as a pan does: on a new
        // zoom the title bar places the dot again at its new size.
        shownZoom = scroll.magnification
        zoom = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.zoomMayHaveChanged() }
        }
        refresh()
    }

    override func draw(_ dirtyRect: NSRect) {
        attention?.drawDot(in: bounds)
    }

    private func zoomMayHaveChanged() {
        guard let now = enclosingScrollView?.magnification, now != shownZoom else { return }
        shownZoom = now
        superview?.needsLayout = true
    }

    private func refresh() {
        attention = card.flatMap { CanvasAttention.shared.card($0.surfaceTree.map(\.id)) }
    }
}

/// A zone's rollup beside its label: the most urgent agent's dot and the
/// counts, in the caption's color. Text only: clicks go to what's under it.
final class OrcaZoneRollup: NSView {
    private let zone: UUID
    var color: NSColor = .secondaryLabelColor {
        didSet { if color != oldValue { needsDisplay = true } }
    }
    var isDomain = false {
        didSet { if isDomain != oldValue { refit() } }
    }
    private var rollup: AttentionRollup? {
        didSet { if rollup != oldValue { refit() } }
    }
    private var watch: AnyCancellable?

    init(zone: UUID) {
        self.zone = zone
        super.init(frame: .zero)
        watch = CanvasAttention.shared.$rollups.sink { [weak self] rollups in
            guard let self else { return }
            rollup = rollups[self.zone]
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var font: NSFont { .systemFont(ofSize: isDomain ? 11 : 11.5, weight: .medium) }
    private var dot: CGFloat { isDomain ? 8 : 9 }
    private static let spacing: CGFloat = 5

    /// Its width beside the label; none with no agent in the zone.
    var width: CGFloat {
        guard let rollup else { return 0 }
        let text = (rollup.label as NSString).size(withAttributes: [.font: font]).width
        return (dot + Self.spacing + text).rounded(.up)
    }

    private func refit() {
        setAccessibilityLabel(rollup?.label)
        needsDisplay = true
        superview?.needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let rollup else { return }
        rollup.top.drawDot(in: CGRect(x: 0, y: (bounds.height - dot) / 2, width: dot, height: dot))
        let text = NSAttributedString(string: rollup.label, attributes: [.font: font, .foregroundColor: color])
        let height = text.size().height
        text.draw(
            with: CGRect(x: dot + Self.spacing, y: (bounds.height - height) / 2,
                         width: max(0, bounds.width - dot - Self.spacing), height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// How many of the canvas's panes need you, on the Jump button.
struct OrcaJumpCount: View {
    @ObservedObject private var attention = CanvasAttention.shared

    var body: some View {
        if !attention.waiting.isEmpty {
            Text("\(attention.waiting.count)")
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14, minHeight: 14)
                .background(Capsule().fill(Color(nsColor: attention.waiting.first
                    .flatMap { attention.byPane[$0] }?.color ?? .systemOrange)))
                .offset(x: 7, y: -6)
                .allowsHitTesting(false)
                .accessibilityLabel("\(attention.waiting.count) need you")
        }
    }
}
#endif
