#if os(macOS)
import AppKit
import LosttyRemote
import SwiftUI

/// A card's title bar: the title and a pencil that renames the card, and
/// the project pill and agent state. No window buttons: its menu closes it. Dragging it moves the card (and the rest of the
/// selection with a selected card), and a lone card off the canvas makes it
/// a window again (CanvasUnmerge); double-clicking zooms to the card at
/// 100%; its menu moves the card to a window or closes it.
final class CardHeaderView: NSView {
    private let card: CardController
    private weak var canvas: CanvasController?
    private let content: PassthroughHostingView<CardHeaderContent>
    private let rename: CardRenameButton
    /// Orca: a row per terminal, when the card holds its royal's helpers.
    private let stack: OrcaStackRows
    /// Where a drag started, and where the cards it moves were then.
    private var start: (point: CGPoint, origins: [UUID: CGPoint])?
    /// Whether the press moved the card: a press that didn't picks a row.
    private var dragged = false
    /// Where the press was, in the window: a wobble shorter than
    /// `dragSlop` is still a click.
    private var pressedAt: CGPoint = .zero
    private static let dragSlop: CGFloat = 3

    init(card: CardController, canvas: CanvasController) {
        self.card = card
        self.canvas = canvas
        let rename = CardRenameButton { [weak card] in card?.promptTabTitle() }
        self.rename = rename
        stack = OrcaStackRows(card: card, canvas: canvas)
        content = PassthroughHostingView(rootView: CardHeaderContent(card: card) { rename.frame = $0 })
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(content)
        addSubview(rename)
        addSubview(stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Orca: whether the card is in view, so its rows stop looking for new
    /// titles while it isn't.
    func setOnScreen(_ shown: Bool) {
        stack.setOnScreen(shown)
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let chrome = card.sidebar.chromeColor ?? .windowBackgroundColor
        layer?.backgroundColor = (LosttyWindowStyle.isMockup ? card.paneColor ?? chrome : chrome).cgColor
        rename.isHidden = LosttyWindowStyle.isMockup
    }

    override func layout() {
        super.layout()
        content.frame = bounds
        stack.frame = bounds
        let stacked = !OrcaStack.headerRows(of: card).isEmpty
        content.isHidden = stacked
        stack.isHidden = !stacked
        rename.isHidden = stacked || LosttyWindowStyle.isMockup
    }

    override func mouseDown(with event: NSEvent) {
        canvas?.focus(card)
        if event.clickCount == 2 {
            canvas?.zoom(to: card)
            return
        }
        guard let canvas, let point = documentPoint(event) else { return }
        start = (point, canvas.beginMove(card.id))
        dragged = false
        pressedAt = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let canvas, let start else { return }
        // Off the canvas, a lone card holds still while it counts down.
        guard start.origins.count > 1 || !CanvasUnmerge.shared.dragged(card, on: canvas) else { return }
        guard let point = documentPoint(event) else { return }
        let moved = hypot(event.locationInWindow.x - pressedAt.x, event.locationInWindow.y - pressedAt.y)
        guard dragged || moved >= Self.dragSlop else { return }
        dragged = true
        canvas.move(start.origins, by: CGSize(width: point.x - start.point.x, height: point.y - start.point.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        CanvasUnmerge.shared.cancel()
        canvas?.endMove()
        // Orca: a click on a stack's row shows its terminal.
        if !dragged, !stack.isHidden { stack.click(at: convert(event.locationInWindow, from: nil)) }
    }

    /// Orca: a sideways scroll moves a stack's tabs; any other pans the canvas.
    override func scrollWheel(with event: NSEvent) {
        if stack.isHidden || !stack.scroll(event) { super.scrollWheel(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Rename…", action: #selector(renameCard), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Move to Window", action: #selector(moveToWindow), keyEquivalent: "").target = self
        let awake = menu.addItem(withTitle: "Keep Awake", action: #selector(toggleKeepAwake), keyEquivalent: "")
        awake.target = self
        awake.state = keptAwake ? .on : .off
        awake.toolTip = "Lostty won't put this card's Claude to sleep when it's idle."
        menu.addItem(.separator())
        // Orca: a race entry kept, or a worktree Lostty made thrown away.
        if let keep = RaceKeep.menuItem(for: card) { menu.addItem(keep) }
        if let discard = WorktreeDiscard.menuItem(for: card) { menu.addItem(discard) }
        menu.addItem(withTitle: "Close Card", action: #selector(closeCard), keyEquivalent: "").target = self
        canvas?.orcaAddReviewItems(to: menu, card: card)
        return menu
    }

    @objc private func closeCard() {
        card.closeCard()
    }

    @objc private func renameCard() {
        card.promptTabTitle()
    }

    private var keptAwake: Bool {
        guard let canvas else { return false }
        return card.surfaceTree.contains { canvas.isKeptAwake($0.id) }
    }

    @objc private func toggleKeepAwake() {
        canvas?.setKeepAwake(!keptAwake, for: card)
    }

    @objc private func moveToWindow() {
        canvas?.moveToWindow(card)
    }

    private func documentPoint(_ event: NSEvent) -> CGPoint? {
        enclosingScrollView?.documentView?.convert(event.locationInWindow, from: nil)
    }
}

/// A Mac window's red, yellow and green buttons, for a card: colored on the
/// focused card while the canvas is the active window, and gray otherwise,
/// as on inactive windows, with their symbols while the pointer is over
/// them. In the Mockup window style they're smaller and gray until the
/// pointer is over them. Red closes the card, yellow
/// zooms out to every card, green zooms to the card at 100%. AppKit, so
/// they take clicks however far the canvas is zoomed.
final class CardWindowButtons: NSView {
    enum Button: CaseIterable {
        case close, minimize, zoom
    }

    static var diameter: CGFloat { LosttyWindowStyle.isMockup ? 10 : 12 }
    static var spacing: CGFloat { LosttyWindowStyle.isMockup ? 6 : 8 }
    static let inset: CGFloat = 12
    static var width: CGFloat {
        let count = CGFloat(Button.allCases.count)
        return count * diameter + (count - 1) * spacing
    }

    var isActive = true {
        didSet { if isActive != oldValue { needsDisplay = true } }
    }
    private var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true } }
    }
    private let action: (Button) -> Void
    private var pressed: Button?

    init(action: @escaping (Button) -> Void) {
        self.action = action
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width, height: Self.diameter)
    }

    /// Gray while the canvas isn't the active window, and in the Mockup
    /// window style.
    private var lit: Bool { isActive && window?.isKeyWindow == true && !LosttyWindowStyle.isMockup }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyChanged), name: name, object: window)
        }
    }

    @objc private func keyChanged() {
        needsDisplay = true
    }

    private func rect(_ button: Button) -> NSRect {
        let index = CGFloat(Button.allCases.firstIndex(of: button) ?? 0)
        return NSRect(x: index * (Self.diameter + Self.spacing), y: 0, width: Self.diameter, height: Self.diameter)
    }

    private func button(at point: NSPoint) -> Button? {
        Button.allCases.first { rect($0).insetBy(dx: -Self.spacing / 2, dy: -4).contains(point) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for button in Button.allCases {
            let circle = NSBezierPath(ovalIn: rect(button).insetBy(dx: 0.25, dy: 0.25))
            let (fill, stroke) = colors(button, dark: dark)
            fill.setFill()
            circle.fill()
            // The mockup's buttons are flat.
            if !LosttyWindowStyle.isMockup {
                stroke.setStroke()
                circle.lineWidth = 0.5
                circle.stroke()
            }
            if hovering, lit || LosttyWindowStyle.isMockup { drawSymbol(button) }
        }
    }

    private func colors(_ button: Button, dark: Bool) -> (NSColor, NSColor) {
        guard lit || hovering else {
            // The mockup's dimmed buttons (#4A4552, #D6D3DC).
            let gray = dark
                ? NSColor(srgbRed: 0.290, green: 0.271, blue: 0.322, alpha: 1)
                : NSColor(srgbRed: 0.839, green: 0.827, blue: 0.863, alpha: 1)
            return (gray, gray)
        }
        switch button {
        case .close: return (NSColor(srgbRed: 1, green: 0.373, blue: 0.341, alpha: 1), NSColor(srgbRed: 0.878, green: 0.267, blue: 0.243, alpha: 1))
        case .minimize: return (NSColor(srgbRed: 0.996, green: 0.737, blue: 0.180, alpha: 1), NSColor(srgbRed: 0.871, green: 0.631, blue: 0.137, alpha: 1))
        case .zoom: return (NSColor(srgbRed: 0.157, green: 0.784, blue: 0.251, alpha: 1), NSColor(srgbRed: 0.102, green: 0.671, blue: 0.161, alpha: 1))
        }
    }

    private func drawSymbol(_ button: Button) {
        let name = switch button {
        case .close: "xmark"
        case .minimize: "minus"
        case .zoom: "plus"
        }
        let config = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)
            .applying(.init(paletteColors: [NSColor(white: 0, alpha: 0.55)]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let r = rect(button)
        image.draw(in: NSRect(x: r.midX - image.size.width / 2, y: r.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: -4, dy: -4),
                                       options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return button(at: local) != nil ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        pressed = button(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, button(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
        action(pressed)
    }
}

/// What a card's title bar shows: the focused pane's
/// project pill (its repo and branch, hidden outside a repo), folder icon,
/// the key of the ticket working in it, its Claude's name, the card's title
/// (dimmed after a name, and the first to shorten) and room for its rename
/// pencil (`pencilMoved` places it). The Mockup window style shows only
/// the name and title, on the panes' own color.
struct CardHeaderContent: View {
    static let titleInset: CGFloat = 12

    @ObservedObject var card: CardController
    @ObservedObject private var sidebar: ExtensionSidebarModel
    @ObservedObject private var style = WindowStylePreferences.shared
    /// The agent the focused pane's hooks report; only this card's pane,
    /// so a change elsewhere doesn't redraw it.
    @State private var hookAgent: TerminalAgent?
    /// Whether the focused pane's agent is working, for the smoke.
    @State private var working = false
    let pencilMoved: (CGRect) -> Void

    init(card: CardController, pencilMoved: @escaping (CGRect) -> Void) {
        self.card = card
        sidebar = card.sidebar
        self.pencilMoved = pencilMoved
    }

    private var focusedPane: Ghostty.SurfaceView? {
        sidebar.focusedSurfaceID.flatMap { id in card.surfaceTree.first { $0.id == id } }
    }

    /// Who drives the focused pane: its hooks say, or Claude Code's title
    /// mark does before its first hook.
    private var agent: TerminalAgent? {
        hookAgent ?? (CardController.titleIsClaude(card.title) ? .claude : CardController.launchedAgent(card.title))
    }

    /// A sleeping pane's Claude has quit, but the card is still its: only
    /// Claude sleeps.
    private func readAgent() {
        let seen = sidebar.focusedSurfaceID.flatMap { pane in
            PaneAgentModels.shared.agents[pane] ?? (PaneSleep.shared.phase(pane) != nil ? .claude : nil)
        }
        if hookAgent != seen { hookAgent = seen }
    }

    var body: some View {
        HStack(spacing: 6) {
            if style.isMockup {
                mockupTitle.orcaSmokeText()
            } else {
                title(size: 13, color: .primary.opacity(0.8)).orcaSmokeText()
            }
            Spacer(minLength: 8)
            RaceDiffChip(card: card)
            if card.checkingClose {
                Text("Checking…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
                    .help("Asking the agent whether its work is done")
            }
        }
        .padding(.leading, Self.titleInset)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Its agent is working: smoke drifts across the title bar, as on a
        // stack's rows.
        .orcaSmoke(working: working, tint: card.canvas.flatMap { canvas in
            canvas.model.card(card.id).flatMap { canvas.zoneTint(of: $0.frame) }
        })
        .onReceive(ClaudeRuntime.shared.$phases) { phases in
            let now: Bool = if let pane = sidebar.focusedSurfaceID, case .racing = phases[pane] { true } else { false }
            if working != now { working = now }
        }
        .coordinateSpace(name: Self.space)
        .onReceive(PaneAgentModels.shared.$agents) { _ in readAgent() }
        .onReceive(PaneSleep.shared.$phases) { _ in readAgent() }
        .onChange(of: sidebar.focusedSurfaceID) { readAgent() }
    }

    private var mockupTitleColor: Color {
        let skin = sidebar.focusedSurfaceID.flatMap { SkinsRuntime.shared.manager.effectiveSkin($0) }
        let bar = card.paneColor ?? sidebar.chromeColor ?? .windowBackgroundColor
        return Color(nsColor: LosttyWindowStyle.titleColor(skin: skin, bar: bar).withAlphaComponent(1))
    }

    /// The Mockup window style's: the agent's name and a ticket's key, and
    /// the title under them, a little bigger. Only the title when there's
    /// no name.
    private var mockupTitle: some View {
        let topic = CardController.bareTopic(title: card.title, claim: card.claim, recap: card.titleOverride == nil ? card.recap : nil)
        return HStack(spacing: 8) {
            if let agent { AgentLogo(agent: agent, size: 20, ink: mockupTitleColor) }
            VStack(alignment: .leading, spacing: 2) {
                if card.agentName != nil || card.ticketKey != nil { mockupName }
                if !topic.isEmpty || card.agentName == nil {
                    Text(topic)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(mockupTitleColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    private var mockupName: some View {
        HStack(spacing: 6) {
            if let name = card.agentName {
                Text(name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(mockupTitleColor.opacity(0.7))
                    .lineLimit(1)
            }
            if let key = card.ticketKey {
                Text(key)
                    .font(PaneFont.mono(10.5, .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    .help("Working on \(key)")
            }
        }
    }

    private func title(size: CGFloat, color: Color) -> some View {
        HStack(spacing: 6) {
            ProjectPill(model: card.sidebar)
                .layoutPriority(1)
            if let pane = focusedPane { CardFolderIcon(pane: pane).id(ObjectIdentifier(pane)) }
            if let key = card.ticketKey {
                Text(key)
                    .font(PaneFont.mono(size - 1.5, .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    .help("Working on \(key)")
            }
            if let agent { AgentLogo(agent: agent, size: size + 1, ink: color) }
            if let name = card.agentName {
                Text(name)
                    .font(PaneFont.mono(size, .bold))
                    .foregroundStyle(color)
                    .fixedSize()
            }
            Text(CardController.bareTopic(title: card.title, claim: card.claim, recap: card.titleOverride == nil ? card.recap : nil))
                .font(PaneFont.mono(size, card.agentName == nil ? .bold : .regular))
                .foregroundStyle(card.agentName == nil ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.tail)
            Color.clear
                .frame(width: CardRenameButton.size, height: CardRenameButton.size)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { pencilMoved($0) }
        }
    }

    private static let space = "CardHeaderContent"
}

/// The logo of the agent driving a pane: Claude's, OpenAI's for Codex,
/// Gemini's for Gemini (agy), in its own colour (Codex's in the title's ink).
struct AgentLogo: View {
    let agent: TerminalAgent
    let size: CGFloat
    let ink: Color

    var body: some View {
        Image(Self.image(agent))
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(color)
            .help(agent.name)
    }

    static func image(_ agent: TerminalAgent) -> String {
        switch agent {
        case .claude: "AgentClaude"
        case .codex: "AgentCodex"
        case .agy: "AgentGemini"
        }
    }

    private var color: Color {
        switch agent {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: ink
        case .agy: Color(red: 0.19, green: 0.53, blue: 1)
        }
    }
}

/// The pencil after a card's title: asks for a new title for the card.
/// AppKit, as the window buttons are, so it takes clicks at any zoom.
final class CardRenameButton: NSView {
    static let size: CGFloat = 18

    private let action: () -> Void
    private var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true } }
    }

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        toolTip = "Rename"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [NSColor.labelColor.withAlphaComponent(hovering ? 1 : 0.65)]))
        guard let image = NSImage(systemSymbolName: "pencil", accessibilityDescription: "Rename")?
            .withSymbolConfiguration(config) else { return }
        image.draw(in: NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
}

/// The folder a pane is in, as a window's title bar shows it (its proxy
/// icon): the folder's own Finder icon. Follows only the pane's folder, not
/// the pane, which publishes on every mouse move over it.
private struct CardFolderIcon: View {
    let pane: Ghostty.SurfaceView
    @State private var folder: (path: String, icon: NSImage)?

    var body: some View {
        Group {
            if let folder {
                Image(nsImage: folder.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 16, height: 16)
                    .help(folder.path)
            }
        }
        .onReceive(pane.$pwd) { pwd in
            let path = pwd.flatMap { $0.isEmpty ? nil : $0 }
            // Subscribing sends the folder again: only a new one is news.
            guard path != folder?.path else { return }
            folder = path.map { ($0, NSWorkspace.shared.icon(forFile: $0)) }
        }
    }
}
#endif
