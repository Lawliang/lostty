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
    /// Each row sits where a lone card's title does: no air above the
    /// first, and air below the last before the terminal.
    static let topPadding: CGFloat = 0
    static let bottomPadding: CGFloat = 16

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

    /// The terminal the card shows: its zoomed pane.
    static func shown(in card: CardController) -> Ghostty.SurfaceView? {
        if case .leaf(let view) = card.surfaceTree.zoomed { return view }
        return nil
    }

    /// The card's header: one row, or the stack's.
    static func headerHeight(of card: CardController) -> CGFloat {
        let count = rows(of: card).count
        return count == 0 ? CardView.headerHeight : topPadding + CGFloat(count) * rowHeight + bottomPadding
    }

    /// Which row `y`, down from the header's top, falls in.
    static func row(at y: CGFloat, rows: [Ghostty.SurfaceView]) -> Ghostty.SurfaceView? {
        guard y >= topPadding else { return nil }
        let index = Int((y - topPadding) / rowHeight)
        return rows.indices.contains(index) ? rows[index] : nil
    }

    /// Shows `pane` in its card and gives it the keyboard.
    static func show(_ pane: Ghostty.SurfaceView, in card: CardController) {
        zoom(card, to: pane)
        card.focusSurface(pane)
    }

    /// A stack always shows one terminal: after a pane opens or goes, the
    /// focused one, else the royal.
    static func keepOneShown(_ card: CardController) {
        let rows = rows(of: card)
        guard let first = rows.first, shown(in: card) == nil else { return }
        zoom(card, to: card.focusedSurface.flatMap { rows.contains($0) ? $0 : nil } ?? first)
    }

    /// Focus moved to a hidden terminal of a stack (an arrow, a notice):
    /// show it.
    static func reveal(_ pane: Ghostty.SurfaceView, in card: CardController) {
        guard !rows(of: card).isEmpty, shown(in: card) !== pane else { return }
        zoom(card, to: pane)
    }

    private static func zoom(_ card: CardController, to pane: Ghostty.SurfaceView) {
        guard let node = card.surfaceTree.root?.node(view: pane), card.surfaceTree.zoomed != node else { return }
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

/// Orca: a stack card's header, in place of its one-row title: a row per
/// terminal. Takes no clicks; the header picks the row (CardHeaderView).
/// The row under the pointer, for its hover tint.
@MainActor
final class OrcaStackHover: ObservableObject {
    @Published var pane: UUID?
}

final class OrcaStackRows: NSView {
    private let card: CardController
    private let host: PassthroughHostingView<OrcaStackRowsContent>
    private let hover = OrcaStackHover()

    init(card: CardController, canvas: CanvasController) {
        self.card = card
        host = PassthroughHostingView(rootView: OrcaStackRowsContent(card: card, canvas: canvas, hover: hover))
        super.init(frame: .zero)
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        host.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { point(event) }
    override func mouseMoved(with event: NSEvent) { point(event) }
    override func mouseExited(with event: NSEvent) { set(nil) }

    private func point(_ event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        set(isHidden ? nil : OrcaStack.row(at: y, rows: OrcaStack.rows(of: card))?.id)
    }

    private func set(_ pane: UUID?) {
        if hover.pane != pane { hover.pane = pane }
    }
}

struct OrcaStackRowsContent: View {
    @ObservedObject var card: CardController
    weak var canvas: CanvasController?
    @ObservedObject var hover: OrcaStackHover
    @ObservedObject private var spawn = SpawnCap.shared
    @ObservedObject private var titles = OrcaRowTitles.shared
    @ObservedObject private var agents = PaneAgentModels.shared
    @ObservedObject private var runtime = ClaudeRuntime.shared

    var body: some View {
        // Titles and names change without telling SwiftUI: a look each
        // second.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let rows = OrcaStack.rows(of: card, parents: spawn.parents)
            let shown = OrcaStack.shown(in: card)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, pane in
                    row(pane, royal: index == 0, shown: pane === shown)
                        .frame(height: OrcaStack.rowHeight)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, OrcaStack.topPadding)
        }
    }

    /// A copy of a lone card's title bar (CardHeaderContent's mockup
    /// title): the agent's logo, its name above its title.
    private func row(_ pane: Ghostty.SurfaceView, royal: Bool, shown: Bool) -> some View {
        let ink = Color(nsColor: LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupText))
        // Claude's own session name, else its tmux session's (wt-3-2), so
        // every row says which terminal it is.
        let name = canvas.flatMap { canvas in
            canvas.agentName(of: pane.id) ?? TmuxOwnership.showing(
                pane.id, ownedBy: ProcessInfo.processInfo.processIdentifier, in: canvas.tmuxSessions
            ).first?.name
        }
        let topic = topic(of: pane, royal: royal)
        return HStack(spacing: 8) {
            if let agent = agents.agents[pane.id] ?? CardController.launchedAgent(pane.title) {
                AgentLogo(agent: agent, size: 20, ink: ink)
            }
            VStack(alignment: .leading, spacing: 2) {
                // The job its agent named (`lostty +job`) before the name:
                // "Build · wt-3-2".
                let job = titles.rows[pane.id.uuidString]?.job
                if job != nil || name != nil {
                    HStack(spacing: 10) {
                        if let job { Text(job).foregroundStyle(ink.opacity(0.7)) }
                        // The mockup's crown or wool cap, a gap on each side.
                        OrcaTierGlyph(royal: royal)
                            .frame(width: royal ? 12 : 14, height: royal ? 10 : 11)
                        if let name { Text(name).foregroundStyle(ink.opacity(0.4)) }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                }
                if !topic.isEmpty || name == nil {
                    Text(topic)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 6)
        }
        // A helper sits under its royal, indented.
        .padding(.leading, CardHeaderContent.titleInset + (royal ? 0 : 26))
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Its agent is working: the character shader drifts behind the
        // left of the row.
        .background(alignment: .leading) {
            GeometryReader { geometry in
                OrcaWorkingShader(working: working(pane), seed: Double(abs(pane.id.hashValue % 1000)) / 10)
                    // As long as the mockup's: about 140pt, less on a narrow card.
                    .frame(width: min(140, geometry.size.width * 0.46), height: geometry.size.height)
            }
        }
        // The shown row keeps the hover tint.
        .background(Color.white.opacity(shown || hover.pane == pane.id ? 0.06 : 0))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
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

/// A row's tier, flat and small: a gold crown, or a peasant's brown wool
/// cap (OrcaBadgeArt's shape without its shading).
struct OrcaTierGlyph: View {
    let royal: Bool

    var body: some View {
        Canvas { context, size in
            if royal {
                let scale = min(size.width / 10, size.height / 8)
                var crown = Path()
                for (index, point) in [(1, 7), (9, 7), (9.5, 1.5), (7, 4), (5, 0.5), (3, 4), (0.5, 1.5)].enumerated() {
                    let at = CGPoint(x: point.0 * scale, y: point.1 * scale)
                    if index == 0 { crown.move(to: at) } else { crown.addLine(to: at) }
                }
                crown.closeSubpath()
                context.fill(crown, with: .color(Color(red: 0.92, green: 0.75, blue: 0.24)))
            } else {
                let scale = min(size.width / 64, size.height / 50)
                context.translateBy(x: 32 * scale, y: 24 * scale)
                context.scaleBy(x: scale, y: scale)
                var cap = Path()
                cap.move(to: CGPoint(x: -28, y: 12))
                cap.addCurve(to: CGPoint(x: 2, y: -20), control1: CGPoint(x: -30, y: -8), control2: CGPoint(x: -16, y: -22))
                cap.addCurve(to: CGPoint(x: 30, y: 8), control1: CGPoint(x: 16, y: -18), control2: CGPoint(x: 26, y: -6))
                cap.addCurve(to: CGPoint(x: 22, y: 14), control1: CGPoint(x: 32, y: 16), control2: CGPoint(x: 26, y: 20))
                cap.addCurve(to: CGPoint(x: 8, y: -2), control1: CGPoint(x: 18, y: 6), control2: CGPoint(x: 14, y: 0))
                cap.addCurve(to: CGPoint(x: 14, y: 12), control1: CGPoint(x: 12, y: 6), control2: CGPoint(x: 14, y: 12))
                cap.closeSubpath()
                context.fill(cap, with: .color(Color(red: 0.647, green: 0.514, blue: 0.373)))
                var brim = Path()
                brim.move(to: CGPoint(x: -30, y: 10))
                brim.addQuadCurve(to: CGPoint(x: 16, y: 12), control: CGPoint(x: -4, y: 18))
                brim.addLine(to: CGPoint(x: 16, y: 18))
                brim.addQuadCurve(to: CGPoint(x: -30, y: 16), control: CGPoint(x: -4, y: 24))
                brim.closeSubpath()
                context.fill(brim, with: .color(Color(red: 0.353, green: 0.255, blue: 0.176)))
            }
        }
        .accessibilityLabel(royal ? "Royal" : "Peasant")
    }
}

/// A working row's background: each cell picks a character by the
/// brightness of a cloud drifting right under a travelling crest, breathing
/// and fading out toward the right. When the work ends it fades away.
struct OrcaWorkingShader: View {
    let working: Bool
    /// Offsets its clock, so no two rows run the same loop.
    let seed: Double
    @State private var live = false

    private static let ramp = Array(" ·:-=+*#").map(String.init)
    private static let cell = CGSize(width: 6, height: 9)

    var body: some View {
        Group {
            if live {
                TimelineView(.animation(minimumInterval: 1.0 / 15)) { timeline in
                    Canvas { context, size in
                        Self.draw(&context, size: size, time: timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600) + seed)
                    }
                }
            }
        }
        .opacity(working ? 1 : 0)
        .animation(.easeOut(duration: 1.6), value: working)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { live = working }
        .onChange(of: working) { _, now in
            if now {
                live = true
            } else {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.7))
                    if !working { live = false }
                }
            }
        }
    }

    private static func draw(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let ink = Color(nsColor: LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupText))
        let glyphs = ramp.map { context.resolve(Text($0).font(.system(size: 9, design: .monospaced)).foregroundStyle(ink)) }
        let breath = 0.6 + 0.4 * sin(time * 1.5)
        var y = 0.0
        while y < size.height {
            var x = 0.0
            while x < size.width {
                let along = x / size.width
                let fade = along < 0.2 ? 1 : max(0, 1 - (along - 0.2) / 0.8)
                let flow = noise(x * 0.035 - time * 0.9, y * 0.09 + time * 0.15)
                let crest = 0.5 + 0.5 * sin(x * 0.045 - time * 2.4)
                let value = (0.55 * flow + 0.45 * crest) * breath * fade * fade
                let index = min(ramp.count - 1, Int(value * 1.25 * Double(ramp.count)))
                if index > 0 {
                    context.opacity = 0.12 + 0.3 * value
                    context.draw(glyphs[index], at: CGPoint(x: x, y: y), anchor: .topLeading)
                }
                x += cell.width
            }
            y += cell.height
        }
    }

    private static func hash(_ x: Double, _ y: Double) -> Double {
        let value = sin(x * 127.1 + y * 311.7) * 43758.5453
        return value - value.rounded(.down)
    }

    /// Smooth value noise, 0...1.
    private static func noise(_ x: Double, _ y: Double) -> Double {
        let xi = x.rounded(.down), yi = y.rounded(.down)
        var fx = x - xi, fy = y - yi
        fx = fx * fx * (3 - 2 * fx)
        fy = fy * fy * (3 - 2 * fy)
        let a = hash(xi, yi), b = hash(xi + 1, yi), c = hash(xi, yi + 1), d = hash(xi + 1, yi + 1)
        return a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy
    }
}

#endif
