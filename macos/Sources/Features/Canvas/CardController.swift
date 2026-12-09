#if os(macOS)
import AppKit
import Combine
import GhosttyKit
import LosttyRemote

/// One card on the canvas: a split group run exactly as a window's panes
/// are (splits, closing, focus, zoom, undo, close confirmations), by the
/// same base controller. It has no window of its own: `window` is the
/// canvas's, whose delegate (CanvasController) passes on what a card needs
/// to hear, and the card sits in the responder chain under its view.
final class CardController: BaseTerminalController {
    let id = UUID()
    private(set) weak var canvas: CanvasController?
    /// The card's own bottom bar (usage, or the apps), as a window has (no
    /// notifications: the canvas has one stack for every card); also what
    /// its header's pill and its light follow.
    let sidebar = ExtensionSidebarModel(notifications: false)
    private var appearanceCancellables: Set<AnyCancellable> = []

    init(
        _ ghostty: Ghostty.App, canvas: CanvasController,
        tree: SplitTree<Ghostty.SurfaceView>? = nil, baseConfig: Ghostty.SurfaceConfiguration? = nil
    ) {
        self.canvas = canvas
        super.init(ghostty, baseConfig: baseConfig, surfaceTree: tree)
        // As in a new window, the first pane starts focused.
        focusedSurface = surfaceTree.first
        sidebar.focusedSurfaceID = focusedSurface?.id
        // Closing a sidebar app hands keyboard focus back to the pane.
        sidebar.focusTerminal = { [weak self] in
            if let surface = self?.focusedSurface { Ghostty.moveFocus(to: surface) }
        }
        // The card grows down for the strip of subagents and shells.
        sidebar.resizeForTasks = { [weak self] delta in
            guard let self, let canvas = self.canvas, let view = canvas.view(self.id) else { return false }
            var frame = view.frame
            frame.size.height += delta
            canvas.setFrame(frame, of: self.id)
            canvas.cardFrameDidSettle()
            return true
        }
        watchAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The canvas window: close confirmations, key state and the title come
    /// from it. Setting it does nothing; a card owns no window.
    override var window: NSWindow? {
        get { canvas?.window }
        set {}
    }

    /// Whether a card's pane has keyboard focus: the canvas is key, it's the
    /// canvas's focused card, no command palette covers it, and it's the
    /// card's focused pane. At most one pane on the canvas passes.
    static func paneIsFocused(windowIsKey: Bool, cardIsFocused: Bool, paletteShowing: Bool, isFocusedPane: Bool) -> Bool {
        windowIsKey && cardIsFocused && !paletteShowing && isFocusedPane
    }

    var isFocusedCard: Bool { canvas?.focusedCard === self }

    override func syncFocusToSurfaceTree() {
        for surfaceView in surfaceTree {
            surfaceView.focusDidChange(Self.paneIsFocused(
                windowIsKey: window?.isKeyWindow ?? false, cardIsFocused: isFocusedCard,
                paletteShowing: commandPaletteIsShowing, isFocusedPane: surfaceView == focusedSurface))
        }
    }

    /// Every card's view hears the window's focused pane; a card takes only
    /// its own, and then it is the canvas's focused card.
    override func focusedSurfaceDidChange(to surface: Ghostty.SurfaceView?) {
        guard let surface, surfaceTree.contains(surface) else { return }
        canvas?.cardWillFocus(self)
        super.focusedSurfaceDidChange(to: surface)
        sidebar.focusedSurfaceID = surface.id
        watchAppearance()
        canvas?.cardDidFocus(self)
        // Orca: whatever gets the keyboard in a stack is the terminal shown.
        OrcaStack.reveal(surface, in: self)
    }

    /// Panes added or gone: the canvas keeps, retires or brings back the card.
    override func surfaceTreeDidChange(from: SplitTree<Ghostty.SurfaceView>, to: SplitTree<Ghostty.SurfaceView>) {
        super.surfaceTreeDidChange(from: from, to: to)
        watchAppearance()
        canvas?.cardTreeDidChange(self, from: from, to: to)
    }

    /// The card's header and bottom bar take its panes' background,
    /// as a window's title bar does: the focused pane's when it borders the
    /// top, else the top-left pane's.
    override func syncAppearance() {
        let pane = chromePane.map { NSColor($0.backgroundColor ?? $0.derivedConfig.backgroundColor).withAlphaComponent(1) }
        paneColor = pane
        sidebar.cardColor = LosttyWindowStyle.isMockup ? pane : nil
        sidebar.chromeColor = pane.map { LosttyWindowStyle.bar(over: $0) }
    }

    /// The panes' own background: the Mockup window style's title bar is
    /// one surface with them.
    private(set) var paneColor: NSColor?

    private var chromePane: Ghostty.SurfaceView? {
        guard let root = surfaceTree.root else { return nil }
        if let focusedSurface, let node = root.node(view: focusedSurface),
           root.spatial().doesBorder(side: .up, from: node) {
            return focusedSurface
        }
        return root.leftmostLeaf()
    }

    /// Follows the chrome pane's colors as they change (a skin, a theme).
    private func watchAppearance() {
        appearanceCancellables.removeAll()
        syncAppearance()
        guard let pane = chromePane else { return }
        // The publishers fire before the change lands; look once it has.
        pane.$derivedConfig.map { _ in () }.merge(with: pane.$backgroundColor.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.syncAppearance() }
            .store(in: &appearanceCancellables)
    }

    /// The card's own title bar shows its title; only the focused card
    /// titles the canvas window.
    @Published private(set) var title = "Lostty"
    /// The focused pane's Claude's name, as its agents call it, shown
    /// before the title: Claude's own titles, after a handoff all alike,
    /// don't say which terminal it is.
    @Published private(set) var agentName: String?
    /// What the focused pane's Claude last said it works on (`lostty
    /// +ticket working`), shown in place of its own title's topic.
    @Published private(set) var claim: String?
    /// The focused pane's title from Claude's latest recap (RecapTitles),
    /// shown in place of its own title's topic when it claims nothing.
    @Published private(set) var recap: String?
    /// The key of the board ticket working in one of its panes, shown
    /// before the title. Set by CanvasController.showTicketKeys alone.
    @Published var ticketKey: String?

    /// The trash button's check is asking this card's agents whether their
    /// work is done (CanvasCloseCheck).
    @Published var checkingClose = false

    override func applyTitleToWindow() {
        title = windowTitle
        let name = focusedSurface.flatMap { canvas?.agentName(of: $0.id) }
        if agentName != name { agentName = name }
        let claim = focusedSurface.flatMap { canvas?.featureClaims[$0.id]?.first }
        if self.claim != claim { self.claim = claim }
        let recap = focusedSurface.flatMap { RecapTitles.shared.titles[$0.id] }
        if self.recap != recap { self.recap = recap }
        guard isFocusedCard else { return }
        super.applyTitleToWindow()
    }

    /// The header's topic: Claude's own title, or with a claim, the claim
    /// after its title's working mark ("✳ Subagent strip"). Without one, a
    /// recap's title the same way, while Claude still runs there.
    static func topic(title: String, claim: String?, recap: String? = nil) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        // A shell titles the pane with the command it runs: an agent's
        // start line says only which agent it is.
        if claim == nil, let agent = launchedAgent(trimmed) { return agent.name }
        let mark = trimmed.unicodeScalars.first.flatMap { $0 == "✳" || ClaudeRuntime.isSpinner(trimmed) ? Character($0) : nil }
        guard let topic = claim ?? (mark == nil ? nil : recap) else { return title }
        return mark.map { "\($0) \(topic)" } ?? topic
    }

    /// The topic without Claude Code's working mark (✳ or a spinner): the
    /// title bar shows the agent's logo instead.
    static func bareTopic(title: String, claim: String?, recap: String? = nil) -> String {
        let shown = topic(title: title, claim: claim, recap: recap)
        guard let first = shown.unicodeScalars.first, first == "✳" || ClaudeRuntime.isSpinner(shown) else { return shown }
        return String(shown.unicodeScalars.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    /// The agent whose start command `title` is ("agy --model … -i …").
    static func launchedAgent(_ title: String) -> TerminalAgent? {
        let command = title.prefix { !$0.isWhitespace }
        return TerminalAgent.allCases.first { $0 != .claude && $0.command == command }
    }

    /// Claude Code marks its terminal's title with ✳ or a spinner.
    static func titleIsClaude(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.unicodeScalars.first == "✳" || ClaudeRuntime.isSpinner(trimmed)
    }

    /// What Rename starts with: the title the header shows, without its
    /// working mark, which comes and goes with Claude's work.
    static func renameText(title: String, claim: String?, recap: String? = nil) -> String {
        let shown = topic(title: title, claim: claim, recap: recap)
        guard shown != title, let space = shown.firstIndex(of: " ") else { return shown }
        return String(shown[shown.index(after: space)...])
    }

    override func pwdDidChange(to: URL?) {
        guard isFocusedCard else { return }
        super.pwdDidChange(to: to)
    }

    /// Change Title… and the title bar's pencil ask over the card alone,
    /// not with a sheet on the whole canvas.
    override func promptTabTitle() {
        canvas?.views[id]?.beginRename()
    }

    /// Step resizing would size the whole canvas window to one card's cells.
    override func cellSizeDidChange(to: NSSize) {}

    /// Bringing a pane forward (a notification, Branches, Jump) shows its
    /// card first.
    override func focusSurface(_ view: Ghostty.SurfaceView) {
        if surfaceTree.contains(view) { canvas?.reveal(self) }
        OrcaStack.reveal(view, in: self)
        super.focusSurface(view)
    }

    /// While the card's edge or one of its split dividers is dragged, its
    /// panes hold their grids; they resize once, on release.
    func holdGrids(_ hold: Bool) {
        for surface in surfaceTree { surface.canvasResizeHeld = hold }
    }

    /// ⇧⌘W closes the card, not the canvas.
    override func closeWindow(_ sender: Any) {
        closeCard()
    }

    /// Every pane, asking first when one runs something (unless `confirm`
    /// is false: the trash already asked), as closing a window does. Undo
    /// brings the card back.
    func closeCard(confirm: Bool = true) {
        guard let root = surfaceTree.root else { return }
        closeSurface(root, withConfirmation: confirm && surfaceTree.contains(where: { $0.needsConfirmQuit }))
    }
}
#endif
