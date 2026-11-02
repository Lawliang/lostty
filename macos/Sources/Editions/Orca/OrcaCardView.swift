#if os(macOS)
import AppKit

/// An Orca edition card on the canvas, cut like a terminal card: a Mac
/// window's corners, edge and shadow, a title bar with the red, yellow and
/// green buttons that drags it, resize handles, and `body` under it. Core
/// moves, stacks and zones it as any card (`addEditionItem`) and never
/// saves it; the edition keeps it in its own data (OrcaCanvasItems).
final class OrcaCardView: NSView, CanvasStacked {
    let id: UUID
    private weak var canvas: CanvasController?
    private let content = CardContentView()
    private let header: OrcaCardHeader
    private let body: OrcaCardBody
    /// What it shows under its title bar.
    let contents: NSView
    private var handles: [CardEdgeHandle] = []
    private lazy var ring = CanvasSelectionRing(on: self)
    /// Told when the canvas moved or resized it.
    var moved: () -> Void = {}
    var stackIndex = 0
    var isSelectedCard = false {
        didSet { if isSelectedCard != oldValue { updateRing() } }
    }

    init(id: UUID, title: String, accessories: [NSView], body: NSView, canvas: CanvasController, close: @escaping () -> Void) {
        self.id = id
        self.canvas = canvas
        header = OrcaCardHeader(id: id, title: title, accessories: accessories, canvas: canvas, close: close)
        contents = body
        self.body = OrcaCardBody(body)
        super.init(frame: .zero)
        CardView.setUpWindowLook(self, content: content)
        addSubview(content)
        content.addSubview(self.body)
        content.addSubview(header)
        for edges in CanvasModel.handleEdges {
            let handle = CardEdgeHandle(edges: edges, id: id, canvas: canvas)
            handles.append(handle)
            addSubview(handle)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    var title: String {
        get { header.title.stringValue }
        set { header.title.stringValue = newValue }
    }

    override func updateLayer() {
        CardView.updateWindowLook(self, content: content, focused: false)
        content.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        updateRing()
    }

    override func layout() {
        super.layout()
        content.frame = bounds
        layer?.shadowPath = CGPath(
            roundedRect: bounds, cornerWidth: CardView.cornerRadius, cornerHeight: CardView.cornerRadius, transform: nil)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: CardView.headerHeight)
        body.frame = NSRect(
            x: 0, y: CardView.headerHeight, width: bounds.width, height: max(0, bounds.height - CardView.headerHeight))
        for handle in handles { handle.frame = CanvasModel.handleFrame(for: handle.edges, in: bounds) }
        updateRing()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        moved()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        moved()
    }

    func updateRing() {
        ring.update(selected: isSelectedCard, in: bounds, zoom: enclosingScrollView?.magnification ?? 1)
    }

    /// A click on the card while the canvas is zoomed zooms to it at 100%,
    /// where its contents take clicks.
    override func mouseDown(with event: NSEvent) {
        canvas?.bringToFront(id)
        canvas?.zoom(toCard: id)
    }

    override func scrollWheel(with event: NSEvent) {
        enclosingScrollView?.scrollWheel(with: event)
    }

    /// ⌘W in the card closes it, not the canvas.
    @IBAction func close(_ sender: Any?) {
        header.close()
    }
}

/// The card's contents. While the canvas is zoomed SwiftUI and web views
/// misplace clicks, so then every click goes to the card, which zooms to
/// 100%, and a scroll pans the canvas.
private final class OrcaCardBody: NSView {
    init(_ view: NSView) {
        super.init(frame: .zero)
        addSubview(view)
        view.autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        for view in subviews { view.frame = bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        return isZoomed ? superview?.superview : super.hitTest(point)
    }

    /// Zoomed, the card is one element: SwiftUI's own accessibility hit
    /// test loops until Lostty crashes (CardTerminalHost).
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        isZoomed ? self : super.accessibilityHitTest(point)
    }

    private var isZoomed: Bool { (enclosingScrollView?.magnification ?? 1) != 1 }
}

/// The card's title bar: the window buttons, the title, and at the right
/// the card's own controls. Dragging it moves the card; double-clicking
/// zooms to it at 100%.
private final class OrcaCardHeader: NSView {
    let title = OrcaCardLabel(labelWithString: "")
    private let id: UUID
    private weak var canvas: CanvasController?
    private let buttons: CardWindowButtons
    private let accessories: [NSView]
    let close: () -> Void
    private var start: (point: CGPoint, origins: [UUID: CGPoint])?

    init(id: UUID, title: String, accessories: [NSView], canvas: CanvasController, close: @escaping () -> Void) {
        self.id = id
        self.canvas = canvas
        self.accessories = accessories
        self.close = close
        buttons = CardWindowButtons { [weak canvas] button in
            switch button {
            case .close: close()
            case .minimize: canvas?.zoomToFit()
            case .zoom: canvas?.zoom(toCard: id)
            }
        }
        super.init(frame: .zero)
        wantsLayer = true
        self.title.stringValue = title
        self.title.font = .systemFont(ofSize: 13, weight: .semibold)
        self.title.textColor = .labelColor.withAlphaComponent(0.8)
        self.title.lineBreakMode = .byTruncatingMiddle
        self.title.alignment = .center
        addSubview(self.title)
        addSubview(buttons)
        for view in accessories { addSubview(view) }
        buttons.isActive = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override func layout() {
        super.layout()
        let size = buttons.intrinsicContentSize
        buttons.frame = NSRect(
            x: CardWindowButtons.inset, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        var right = bounds.width - 8
        for view in accessories.reversed() where !view.isHidden {
            let fit = view.fittingSize
            right -= fit.width
            view.frame = NSRect(x: right, y: (bounds.height - fit.height) / 2, width: fit.width, height: fit.height)
            right -= 6
        }
        let side = max(buttons.frame.maxX + 12, bounds.width - right)
        let height = title.fittingSize.height
        title.frame = NSRect(x: side, y: (bounds.height - height) / 2, width: max(0, bounds.width - 2 * side), height: height)
    }

    override func mouseDown(with event: NSEvent) {
        canvas?.bringToFront(id)
        if event.clickCount == 2 {
            canvas?.zoom(toCard: id)
            return
        }
        guard let canvas, let point = documentPoint(event) else { return }
        start = (point, canvas.beginMove(id))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let canvas, let start, let point = documentPoint(event) else { return }
        canvas.move(start.origins, by: CGSize(width: point.x - start.point.x, height: point.y - start.point.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        canvas?.cardFrameDidSettle()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Close", action: #selector(closeCard), keyEquivalent: "").target = self
        return menu
    }

    @objc private func closeCard() {
        close()
    }

    private func documentPoint(_ event: NSEvent) -> CGPoint? {
        enclosingScrollView?.documentView?.convert(event.locationInWindow, from: nil)
    }
}

/// A label the title bar's drags pass through.
final class OrcaCardLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
