#if os(macOS)
import AppKit
import Combine
import LosttyRemote
import SwiftUI

/// Orca: a royal's helpers in its own worktree share its card. The card
/// shows one terminal at a time (its split tree zoomed to that pane), under
/// a stack of header rows, one per terminal: the royal first, then its
/// helpers in the order they opened. Clicking a row shows its terminal.
@MainActor
enum OrcaStack {
    /// Each row is as tall as a lone card's title bar, in its colors.
    static var rowHeight: CGFloat { CardView.headerHeight }
    /// Thread Mode's rows leave the terminal at least this tall, else the
    /// card shows Tab Mode.
    static let minTerminal: CGFloat = 120
    /// Room at the header's right end for the mode toggle.
    static let toggleRoom: CGFloat = 38

    /// The card's terminals in row order; empty when it isn't a stack (a
    /// lone pane, or splits the owner made).
    static func rows(of card: CardController, parents: [String: String]? = nil) -> [Ghostty.SurfaceView] {
        let parents = parents ?? SpawnCap.shared.parents
        let panes = Array(card.surfaceTree)
        guard panes.count > 1 else { return [] }
        let ids = Set(panes.map(\.id.uuidString))
        let helper = { (pane: Ghostty.SurfaceView) in parents[pane.id.uuidString].map(ids.contains) ?? false }
        guard panes.contains(where: helper) else { return [] }
        return panes.filter { !helper($0) } + panes.filter(helper)
    }

    /// The rows the header draws: a stack's, or a lone terminal's one row,
    /// so every card has the same header.
    static func headerRows(of card: CardController, parents: [String: String]? = nil) -> [Ghostty.SurfaceView] {
        let stack = rows(of: card, parents: parents)
        guard stack.isEmpty, LosttyWindowStyle.isMockup else { return stack }
        let panes = Array(card.surfaceTree)
        return panes.count == 1 ? panes : []
    }

    /// A lone plain shell's header: a strip to drag the card by, with its
    /// folder.
    static let slimHeight: CGFloat = 24

    /// Claude, Codex or Gemini runs in `pane`, awake or asleep.
    static func runsAgent(_ pane: Ghostty.SurfaceView) -> Bool {
        ClaudeUsageRuntime.shared.sessions.contains(pane.id) || PaneAgentModels.shared.agents[pane.id] != nil
            || PaneSleep.shared.phase(pane.id) != nil || CardController.launchedAgent(pane.title) != nil
    }

    /// The card is one plain shell: a slim header, and no bar.
    static func isSlim(_ card: CardController, parents: [String: String]? = nil) -> Bool {
        let rows = headerRows(of: card, parents: parents)
        return rows.count == 1 && !runsAgent(rows[0])
    }

    /// The terminal the card shows: its zoomed pane.
    static func shown(in card: CardController) -> Ghostty.SurfaceView? {
        if case .leaf(let view) = card.surfaceTree.zoomed { return view }
        return nil
    }

    /// The card's header: one row, the stack's rows (Thread Mode), or the
    /// one row its tabs share (Tab Mode).
    static func headerHeight(of card: CardController) -> CGFloat {
        if let sliding = OrcaStackModes.shared.sliding[card.id] { return sliding }
        return headerHeight(of: card, tabbed: isTabbed(card))
    }

    /// Whether Thread Mode's rows leave the terminal room on the card.
    static func fitsThread(_ card: CardController) -> Bool {
        guard let height = card.canvas?.views[card.id]?.bounds.height, height > 0 else { return true }
        return CGFloat(headerRows(of: card).count) * rowHeight + minTerminal <= height
    }

    /// The card shows Tab Mode: chosen, or Thread Mode doesn't fit.
    static func isTabbed(_ card: CardController) -> Bool {
        OrcaStackModes.shared.isTabbed(card) || !fitsThread(card)
    }

    /// The header's height in Tab Mode (`tabbed`) or Thread Mode, settled.
    static func headerHeight(of card: CardController, tabbed: Bool) -> CGFloat {
        let count = headerRows(of: card).count
        guard count > 0 else { return CardView.headerHeight }
        if isSlim(card) { return slimHeight }
        return CGFloat(tabbed ? 1 : count) * rowHeight
    }

    /// Shows `pane` in its card and gives it the keyboard.
    static func show(_ pane: Ghostty.SurfaceView, in card: CardController) {
        zoom(card, to: pane)
        card.focusSurface(pane)
    }

    /// A stack always shows one terminal: after a pane opens or goes, the
    /// focused one, else the royal. When it stops being a stack, every
    /// terminal shows again, and it leaves Tab Mode.
    static func keepOneShown(_ card: CardController) {
        let rows = rows(of: card)
        guard let first = rows.first else {
            guard zoomedHere.remove(card.id) != nil else { return }
            OrcaStackModes.shared.forget(card)
            if card.surfaceTree.zoomed != nil { card.surfaceTree = SplitTree(root: card.surfaceTree.root, zoomed: nil) }
            return
        }
        guard shown(in: card) == nil else { return }
        zoom(card, to: card.focusedSurface.flatMap { rows.contains($0) ? $0 : nil } ?? first)
    }

    /// The cards a stack zoomed to one terminal, so only those unzoom when
    /// they stop being stacks; a zoom the owner made stays.
    private static var zoomedHere: Set<UUID> = []

    /// Focus moved to a hidden terminal of a stack (an arrow, a notice):
    /// show it.
    static func reveal(_ pane: Ghostty.SurfaceView, in card: CardController) {
        guard !rows(of: card).isEmpty, shown(in: card) !== pane else { return }
        zoom(card, to: pane)
    }

    private static func zoom(_ card: CardController, to pane: Ghostty.SurfaceView) {
        guard let node = card.surfaceTree.root?.node(view: pane), card.surfaceTree.zoomed != node else { return }
        zoomedHere.insert(card.id)
        card.surfaceTree = SplitTree(root: card.surfaceTree.root, zoomed: node)
    }

    /// A helper `asker` opens in its own worktree joins `asker`'s card,
    /// hidden, after its last pane, so the rows keep the order the helpers
    /// opened in: the card keeps showing `asker`, which keeps the keyboard.
    static func join(_ card: CardController, beside asker: Ghostty.SurfaceView,
                     config: Ghostty.SurfaceConfiguration) -> Ghostty.SurfaceView? {
        let last = Array(card.surfaceTree).last ?? asker
        guard let made = card.newSplit(at: last, direction: .right, baseConfig: config) else { return nil }
        zoom(card, to: asker)
        card.focusSurface(asker)
        return made
    }

    /// Whether `folder` is in the same git worktree as `other`. Runs git:
    /// off the main thread.
    nonisolated static func sameWorktree(_ folder: String, _ other: String?) -> Bool {
        guard let other, let top = worktree(of: folder) else { return false }
        return worktree(of: other) == top
    }

    nonisolated private static func worktree(of folder: String) -> String? {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", folder, "rev-parse", "--show-toplevel"]
        let out = Pipe()
        git.standardOutput = out
        git.standardError = FileHandle.nullDevice
        guard (try? git.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        guard git.terminationStatus == 0 else { return nil }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// Orca: what a stack row says that its terminal doesn't, kept by pane in
/// `rows.json`: the title the royal gave a helper (`+open-terminal
/// --title`), since a card's own title is the royal's, and the job its
/// agent named (`lostty +job Build`).
@MainActor
final class OrcaRowTitles: ObservableObject {
    static let shared = OrcaRowTitles(url: OrcaData.folder.appendingPathComponent("rows.json"))

    struct Row: Codable, Equatable {
        var title: String?
        var job: String?
    }

    private let url: URL
    @Published private(set) var rows: [String: Row]

    init(url: URL) {
        self.url = url
        rows = (try? JSONDecoder().decode([String: Row].self, from: Data(contentsOf: url))) ?? [:]
    }

    /// Pane `pane`'s title; panes no longer `open` are forgotten.
    func set(_ title: String, for pane: UUID, open: Set<String>) {
        change(pane, open: open) { $0.title = title }
    }

    /// The job pane `pane`'s agent named; panes no longer `open` are
    /// forgotten.
    func setJob(_ job: String, for pane: UUID, open: Set<String>) {
        change(pane, open: open) { $0.job = job }
    }

    private func change(_ pane: UUID, open: Set<String>, _ edit: (inout Row) -> Void) {
        var next = rows.filter { open.contains($0.key) || $0.key == pane.uuidString }
        edit(&next[pane.uuidString, default: Row()])
        guard next != rows else { return }
        rows = next
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(rows).write(to: url, options: .atomic)
    }

    /// A `lostty +job` report's word, from its user var's JSON; nil for
    /// any other report.
    nonisolated static func job(json: String) -> String? {
        guard let words = try? JSONDecoder().decode([String].self, from: Data(json.utf8)),
              words.count == 2, words[0] == "job" else { return nil }
        let job = words[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return job.isEmpty ? nil : String(job.prefix(24))
    }
}

/// Orca: which stack cards show their terminals as one row of tabs (Tab
/// Mode) instead of stacked rows (Thread Mode, the default). Kept in
/// `modes.json` across restarts, by the royal's pane, since a card's id
/// is new each launch.
@MainActor
final class OrcaStackModes: ObservableObject {
    static let shared = OrcaStackModes(url: OrcaData.folder.appendingPathComponent("modes.json"))

    private let url: URL
    @Published private(set) var tabbed: Set<String> {
        didSet {
            guard tabbed != oldValue else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(tabbed).write(to: url, options: .atomic)
        }
    }

    init(url: URL) {
        self.url = url
        tabbed = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))) ?? []
    }

    /// A card's header height while its change of mode slides
    /// (OrcaStackRows), in place of the settled one.
    var sliding: [UUID: CGFloat] = [:]

    /// A stack's key: its royal's pane.
    static func key(of card: CardController) -> String? {
        OrcaStack.rows(of: card).first?.id.uuidString
    }

    func isTabbed(_ card: CardController) -> Bool {
        Self.key(of: card).map(tabbed.contains) ?? false
    }

    func toggle(_ card: CardController) {
        guard let key = Self.key(of: card) else { return }
        if tabbed.remove(key) == nil { tabbed.insert(key) }
    }

    /// The card stopped being a stack: it starts in Thread Mode next time.
    func forget(_ card: CardController) {
        let next = tabbed.subtracting(card.surfaceTree.map(\.id.uuidString))
        if next != tabbed { tabbed = next }
    }
}

/// The Quiet Precision design's colors (design-handoff/quiet-precision).
enum OrcaLook {
    static let text = Color(red: 0xE8 / 255, green: 0xE2 / 255, blue: 0xEE / 255)
    static let meta = Color(red: 0xA3 / 255, green: 0x9B / 255, blue: 0xA9 / 255)
    /// Under the pointer: a tab that isn't shown, and the bottom bar (#FFFFFF03).
    static let wash = Color.white.opacity(3.0 / 255)
    /// The shown tab and the bottom bar while it's edited: the wash, a
    /// little stronger.
    static let active = Color.white.opacity(10.0 / 255)
    /// A pill under the pointer.
    static let tint = Color(red: 0x2B / 255, green: 0x28 / 255, blue: 0x31 / 255)
    static let surface = Color(red: 0x19 / 255, green: 0x17 / 255, blue: 0x1D / 255)
    static let quick = Animation.easeOut(duration: 0.1)
    static let slide = Animation.timingCurve(0.2, 0.75, 0.25, 1, duration: 0.15)
}

/// What a stack's rows share with the view that takes their clicks: the
/// row under the pointer, where each row and the mode chevron are, and how
/// far Tab Mode's row has scrolled.
@MainActor
final class OrcaStackState: ObservableObject {
    @Published var hover: UUID?
    @Published var overChevron = false
    @Published var scroll: CGFloat = 0
    /// The rows are drawn as Tab Mode's: it lags the mode while the header
    /// slides up into it, so the rows fold away under the terminal.
    @Published var showsTabs = false
    /// The card is in view: its rows look for new titles each second.
    @Published var onScreen = true
    /// In the rows' own space, before the scroll.
    var frames: [UUID: CGRect] = [:] {
        didSet { if frames != oldValue { framesChanged?() } }
    }
    var framesChanged: (() -> Void)?
    var chevron: CGRect = .null
}

/// Orca: a stack card's header, in place of its one-row title: a row per
/// terminal, or one row of tabs. Takes no clicks itself; the header hands
/// it each click and sideways scroll (CardHeaderView).
final class OrcaStackRows: NSView {
    private let card: CardController
    private let host: PassthroughHostingView<OrcaStackRowsContent>
    private let state = OrcaStackState()
    private var modes: AnyCancellable?
    private var slide: Timer?
    private var revealPending = false
    /// A faint line along the bottom, like the bar's on its top.
    private let edge = CALayer()
    private var slim = false
    private var agentsChanged: AnyCancellable?

    init(card: CardController, canvas: CanvasController) {
        self.card = card
        host = PassthroughHostingView(rootView: OrcaStackRowsContent(card: card, canvas: canvas, state: state))
        super.init(frame: .zero)
        state.showsTabs = OrcaStack.isTabbed(card)
        // While it slides, the header cuts the rows off at its bottom.
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(host)
        // An agent starts or ends in a lone card: its header grows or
        // slims.
        slim = OrcaStack.isSlim(card)
        agentsChanged = Publishers.Merge3(
            PaneAgentModels.shared.$agents.map { _ in () },
            ClaudeUsageRuntime.shared.$sessions.map { _ in () },
            PaneSleep.shared.$phases.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            guard let self else { return }
            let now = OrcaStack.isSlim(self.card)
            guard now != self.slim else { return }
            self.slim = now
            self.relayoutCard()
        }
        // Tabs report their places a layout after they appear: the scroll
        // waits for them, or Thread Mode's full-width rows would set it.
        state.framesChanged = { [weak self] in
            guard let self else { return }
            if revealPending, state.showsTabs {
                revealPending = false
                revealShown()
            } else {
                clampScroll()
            }
        }
        edge.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        layer?.addSublayer(edge)
        // The header is taller in Thread Mode: the card lays out again.
        modes = OrcaStackModes.shared.$tabbed
            .map { [weak card] keys in card.flatMap(OrcaStackModes.key(of:)).map(keys.contains) ?? false }
            .removeDuplicates().dropFirst()
            .sink { [weak self] tabbed in
                guard let self else { return }
                // Held at the old mode's height until the slide starts, so
                // no layout in between jumps it there.
                let modes = OrcaStackModes.shared
                modes.sliding[self.card.id] = modes.sliding[self.card.id] ?? OrcaStack.headerHeight(of: self.card, tabbed: !tabbed)
                DispatchQueue.main.async { self.modeChanged() }
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        // As tall as Thread Mode's rows, from the top: sliding, the header
        // shows less of them, and they keep their places.
        host.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, OrcaStack.headerHeight(of: card, tabbed: false)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        edge.zPosition = 1
        CATransaction.commit()
        // A resize can leave Thread Mode no room, or give it back.
        if OrcaStackModes.shared.sliding[card.id] == nil, state.showsTabs != OrcaStack.isTabbed(card) {
            state.showsTabs = OrcaStack.isTabbed(card)
        }
        clampScroll()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopSlide() }
    }

    /// Whether the card is in view (CardView's mode).
    func setOnScreen(_ shown: Bool) {
        if state.onScreen != shown { state.onScreen = shown }
    }

    /// A slide cut short (the card closed): its terminals resize again.
    private func stopSlide() {
        guard let slide else { return }
        slide.invalidate()
        self.slide = nil
        OrcaStackModes.shared.sliding[card.id] = nil
        card.holdGrids(false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { point(event) }
    override func mouseMoved(with event: NSEvent) { point(event) }
    override func mouseExited(with event: NSEvent) { set(nil, chevron: false) }

    private var isTabbed: Bool { OrcaStack.isTabbed(card) }

    /// `point`, in this view, in the rows' space.
    private func inRows(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + state.scroll, y: point.y)
    }

    private func pane(at point: CGPoint) -> UUID? {
        let point = inRows(point)
        return state.frames.first { $0.value.contains(point) }?.key
    }

    /// Whether `point` is on the mode toggle.
    private func onChevron(_ point: CGPoint) -> Bool {
        state.chevron.contains(point)
    }

    private func point(_ event: NSEvent) {
        guard !isHidden else { return set(nil, chevron: false) }
        let point = convert(event.locationInWindow, from: nil)
        set(pane(at: point), chevron: onChevron(point))
    }

    private func set(_ pane: UUID?, chevron: Bool) {
        if state.hover != pane { state.hover = pane }
        if state.overChevron != chevron { state.overChevron = chevron }
    }

    /// A click at `point`: the chevron switches Thread and Tab Mode and
    /// keeps the terminal shown; anywhere else on a row shows its terminal.
    func click(at point: CGPoint) {
        if onChevron(point) {
            OrcaStackModes.shared.toggle(card)
        } else if let id = pane(at: point), let pane = OrcaStack.rows(of: card).first(where: { $0.id == id }) {
            OrcaStack.show(pane, in: card)
            DispatchQueue.main.async { [weak self] in self?.revealShown() }
        }
    }

    /// A sideways scroll moves Tab Mode's row when its tabs don't fit;
    /// false leaves the scroll to the canvas.
    func scroll(_ event: NSEvent) -> Bool {
        guard isTabbed, maxScroll > 0, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
        state.scroll = min(maxScroll, max(0, state.scroll - event.scrollingDeltaX))
        return true
    }

    private var maxScroll: CGFloat {
        guard isTabbed else { return 0 }
        return max(0, (state.frames.values.map(\.maxX).max() ?? 0) + OrcaStack.toggleRoom - bounds.width)
    }

    private func clampScroll() {
        let clamped = min(maxScroll, max(0, state.scroll))
        if clamped != state.scroll { state.scroll = clamped }
    }

    /// The header slides to the new mode's height: up into Tab Mode, the
    /// rows folding away under the terminal, or down into Thread Mode,
    /// uncovering them. The terminals hold their grids until it settles.
    private func modeChanged() {
        let tabbed = isTabbed
        let from = OrcaStackModes.shared.sliding[card.id] ?? OrcaStack.headerHeight(of: card, tabbed: !tabbed)
        let to = OrcaStack.headerHeight(of: card, tabbed: tabbed)
        state.scroll = 0
        if !tabbed { state.showsTabs = false }
        slide?.invalidate()
        let finish = { [weak self] in
            guard let self else { return }
            slide?.invalidate()
            slide = nil
            OrcaStackModes.shared.sliding[card.id] = nil
            if tabbed {
                revealPending = true
                withAnimation(OrcaLook.quick) { self.state.showsTabs = true }
            }
            relayoutCard()
            card.holdGrids(false)
            // Once the tabs have their places: the shown one in view, and the
            // hover where the pointer is now.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.revealShown()
                self?.refreshHover()
            }
        }
        guard from != to, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return finish() }
        card.holdGrids(true)
        let start = CACurrentMediaTime(), duration = 0.2
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = min(1, (CACurrentMediaTime() - start) / duration)
                guard t < 1 else { return finish() }
                // Ease in and out.
                let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
                OrcaStackModes.shared.sliding[self.card.id] = from + (to - from) * eased
                self.relayoutCard()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        slide = timer
    }

    private func refreshHover() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point), !isHidden else { return set(nil, chevron: false) }
        set(pane(at: point), chevron: onChevron(point))
    }

    private func relayoutCard() {
        var view: NSView? = self
        while let next = view, !(next is CardView) { view = next.superview }
        view?.needsLayout = true
        view?.layoutSubtreeIfNeeded()
    }

    /// Scrolls Tab Mode's row until the shown tab is in view.
    private func revealShown() {
        guard isTabbed, let shown = OrcaStack.shown(in: card), let frame = state.frames[shown.id] else { return }
        let room = bounds.width - OrcaStack.toggleRoom
        if frame.maxX - state.scroll > room { state.scroll = frame.maxX - room }
        if frame.minX - state.scroll < 0 { state.scroll = frame.minX }
        clampScroll()
    }
}

private struct OrcaRowFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct OrcaChevronFrame: PreferenceKey {
    static let defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

struct OrcaStackRowsContent: View {
    @ObservedObject var card: CardController
    weak var canvas: CanvasController?
    @ObservedObject var state: OrcaStackState
    @ObservedObject private var spawn = SpawnCap.shared
    @ObservedObject private var titles = OrcaRowTitles.shared
    @ObservedObject private var agents = PaneAgentModels.shared
    @ObservedObject private var runtime = ClaudeRuntime.shared
    @ObservedObject private var usage = ClaudeUsageRuntime.shared
    @ObservedObject private var sleep = PaneSleep.shared

    private static let space = "orca-stack"
    private static let header = "orca-stack-header"

    var body: some View {
        // Titles and names change without telling SwiftUI: a look each
        // second.
        // Off screen, it waits until it's back in view.
        TimelineView(.periodic(from: .now, by: state.onScreen ? 1 : 3600)) { _ in
            let rows = OrcaStack.headerRows(of: card, parents: spawn.parents)
            // A lone terminal is the one shown; it has no mode to switch.
            let lone = rows.count == 1
            let shown = lone ? rows.first : OrcaStack.shown(in: card)
            let tabbed = state.showsTabs && !lone
            VStack(alignment: .leading, spacing: 0) {
                if lone, let pane = rows.first, !OrcaStack.runsAgent(pane) {
                    Text(topic(of: pane, royal: true))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(OrcaLook.meta)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: OrcaStack.slimHeight)
                } else if tabbed {
                    HStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, pane in
                            row(pane, index: index, shown: pane === shown, tabbed: true, lone: lone)
                        }
                    }
                    .padding(.trailing, lone ? 0 : OrcaStack.toggleRoom)
                    .frame(height: OrcaStack.rowHeight)
                    .coordinateSpace(name: Self.space)
                    .offset(x: -state.scroll)
                    // minWidth 0: tabs wider than the header don't widen the
                    // frame, which the stack would then center, pushing the
                    // first tab past the left edge.
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, pane in
                            row(pane, index: index, shown: pane === shown, tabbed: false, lone: lone)
                                .frame(height: OrcaStack.rowHeight)
                        }
                    }
                    .coordinateSpace(name: Self.space)
                }
                Spacer(minLength: 0)
            }
            // One toggle at the header's right end, on the first row, while
            // both modes fit.
            .overlay(alignment: .topTrailing) {
                if !lone, OrcaStack.fitsThread(card) {
                    chevron(tabbed: tabbed)
                        .frame(height: OrcaStack.rowHeight)
                        .padding(.trailing, 8)
                }
            }
            .coordinateSpace(name: Self.header)
            .onPreferenceChange(OrcaRowFrames.self) { state.frames = $0 }
            .onPreferenceChange(OrcaChevronFrame.self) { state.chevron = $0 }
        }
    }

    /// A copy of a lone card's title bar: the agent's logo, then its job,
    /// tier and name above its title. A row in Thread Mode, a tab in Tab
    /// Mode.
    private func row(_ pane: Ghostty.SurfaceView, index: Int, shown: Bool, tabbed: Bool, lone: Bool) -> some View {
        let royal = index == 0
        // A lone terminal's mark is its card's tier: a helper opened from
        // another card wears the cap.
        let crowned = lone ? OrcaTier.of([pane.id], parents: spawn.parents) == .royal : royal
        // Claude's own session name, else its tmux session's (wt-3-2), so
        // every row says which terminal it is.
        let name = canvas.flatMap { canvas in
            canvas.agentName(of: pane.id) ?? TmuxOwnership.showing(
                pane.id, ownedBy: ProcessInfo.processInfo.processIdentifier, in: canvas.tmuxSessions
            ).first?.name
        }
        let topic = topic(of: pane, royal: royal)
        let hovered = state.hover == pane.id
        return HStack(spacing: 9) {
            if let agent = agents.agents[pane.id] ?? CardController.launchedAgent(pane.title) {
                AgentLogo(agent: agent, size: 20, ink: OrcaLook.text)
            }
            VStack(alignment: .leading, spacing: 0) {
                // The job its agent named (`lostty +job`), its tier, its name.
                let job = titles.rows[pane.id.uuidString]?.job
                if job != nil || name != nil {
                    HStack(spacing: 7) {
                        if let job { Text(job) }
                        OrcaTierGlyph(royal: crowned).frame(width: 12, height: 11)
                        if let name { Text(name).opacity(0.76) }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(OrcaLook.meta)
                    .lineLimit(1)
                    .frame(height: 15)
                }
                if !topic.isEmpty || name == nil {
                    Text(topic)
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(OrcaLook.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: 18)
                }
            }
            .orcaSmokeText()
            if !tabbed { Spacer(minLength: 6) }
        }
        // In Thread Mode a helper sits under its royal, indented.
        .padding(.leading, 12 + (royal || tabbed ? 0 : 26))
        .padding(.trailing, tabbed ? 12 : lone ? 8 : OrcaStack.toggleRoom)
        .frame(maxWidth: tabbed ? nil : .infinity, maxHeight: .infinity, alignment: .leading)
        // Its agent is working: smoke drifts across the row, low under its words.
        .orcaSmoke(working: working(pane), tint: zoneTint)
        // The shown row has a white wash; another under the pointer takes
        // the bottom bar's fainter one.
        .background(shown ? OrcaLook.active : hovered ? OrcaLook.wash : .clear)
        .animation(OrcaLook.quick, value: shown)
        .animation(OrcaLook.quick, value: hovered)
        .overlay(alignment: .leading) {
            if tabbed, index > 0 {
                Rectangle().fill(Color.white.opacity(0.086)).frame(width: 1, height: 16)
            }
        }
        .clipped()
        .fixedSize(horizontal: tabbed, vertical: false)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: OrcaRowFrames.self, value: [pane.id: geometry.frame(in: .named(Self.space))])
        })
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// Switches Thread and Tab Mode.
    private func chevron(tabbed: Bool) -> some View {
        let lit = state.overChevron
        return Path { path in
            path.move(to: CGPoint(x: 3.5, y: 8.75))
            path.addLine(to: CGPoint(x: 7, y: 5.25))
            path.addLine(to: CGPoint(x: 10.5, y: 8.75))
        }
        .stroke(lit ? OrcaLook.text : OrcaLook.meta, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .frame(width: 14, height: 14)
        .rotationEffect(.degrees(tabbed ? 180 : 0))
        // A 22 point circle behind it whenever it shows; brighter under
        // the pointer.
        .background(Circle().fill(Color.white.opacity(lit ? 0.07 : 0.035)).frame(width: 22, height: 22))
        .frame(width: 22, height: 26)
        .animation(OrcaLook.quick, value: lit)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: OrcaChevronFrame.self, value: geometry.frame(in: .named(Self.header)))
        })
        .accessibilityLabel(tabbed ? "Expand to Thread Mode" : "Collapse to Tab Mode")
    }

    /// The card's zone's color, for its smoke; read each second with the rows.
    private var zoneTint: NSColor? {
        canvas.flatMap { canvas in canvas.model.card(card.id).flatMap { canvas.zoneTint(of: $0.frame) } }
    }

    private func working(_ pane: Ghostty.SurfaceView) -> Bool {
        if case .racing = runtime.phases[pane.id] { return true }
        return false
    }

    /// The row's title: the one its royal gave it, else its terminal's.
    private func topic(of pane: Ghostty.SurfaceView, royal: Bool) -> String {
        if royal, let title = card.titleOverride { return title }
        if let title = titles.rows[pane.id.uuidString]?.title { return title }
        let recap = RecapTitles.shared.titles[pane.id]
        return CardController.bareTopic(title: pane.title, claim: canvas?.featureClaims[pane.id]?.first, recap: recap)
    }
}

/// A row's tier, flat and small: a gold crown, or a peasant's muted brown
/// cap.
struct OrcaTierGlyph: View {
    let royal: Bool

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 14, y: size.height / 12)
            if royal {
                var crown = Path()
                crown.addLines([(1, 2), (4.5, 5), (7, 1), (9.5, 5), (13, 2), (11.5, 10), (2.5, 10)].map { CGPoint(x: $0.0, y: $0.1) })
                crown.closeSubpath()
                context.fill(crown, with: .color(Color(red: 0xC8 / 255, green: 0xA3 / 255, blue: 0x5C / 255)))
            } else {
                var dome = Path()
                dome.move(to: CGPoint(x: 2, y: 8))
                dome.addLine(to: CGPoint(x: 2, y: 6))
                dome.addArc(center: CGPoint(x: 7, y: 6), radius: 5, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                dome.addLine(to: CGPoint(x: 12, y: 8))
                dome.closeSubpath()
                context.fill(dome, with: .color(Color(red: 0xA3 / 255, green: 0x8A / 255, blue: 0x73 / 255)))
                let brim = Path(roundedRect: CGRect(x: 1, y: 7, width: 12, height: 3), cornerRadius: 1)
                context.fill(brim, with: .color(Color(red: 0x80 / 255, green: 0x6A / 255, blue: 0x59 / 255)))
            }
        }
        .accessibilityLabel(royal ? "Royal" : "Peasant")
    }
}

#endif
