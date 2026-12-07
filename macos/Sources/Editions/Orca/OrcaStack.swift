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
    static let rowHeight: CGFloat = 26
    static let shownHeight: CGFloat = 32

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
        return count == 0 ? CardView.headerHeight : shownHeight + CGFloat(count - 1) * rowHeight
    }

    /// Which row `y`, down from the header's top, falls in.
    static func row(at y: CGFloat, rows: [Ghostty.SurfaceView], shown: Ghostty.SurfaceView?) -> Ghostty.SurfaceView? {
        var top: CGFloat = 0
        for pane in rows {
            let height = pane === shown ? shownHeight : rowHeight
            if y >= top, y < top + height { return pane }
            top += height
        }
        return nil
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
/// agent named (`+ticket job "Build"`).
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

    /// A `+ticket job` report's word, from its user var's JSON; nil for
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
final class OrcaStackRows: NSView {
    private let card: CardController
    private let host: PassthroughHostingView<OrcaStackRowsContent>

    init(card: CardController, canvas: CanvasController) {
        self.card = card
        host = PassthroughHostingView(rootView: OrcaStackRowsContent(card: card, canvas: canvas))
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
}

struct OrcaStackRowsContent: View {
    /// Outside every zone: the off-screen pill's cyan.
    private static let noZone = Color(red: 0.157, green: 0.906, blue: 1)
    @ObservedObject var card: CardController
    weak var canvas: CanvasController?
    @ObservedObject private var spawn = SpawnCap.shared
    @ObservedObject private var titles = OrcaRowTitles.shared
    @ObservedObject private var agents = PaneAgentModels.shared

    var body: some View {
        // Titles, names and waits change without telling SwiftUI: a look
        // each second.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let rows = OrcaStack.rows(of: card, parents: spawn.parents)
            let shown = OrcaStack.shown(in: card)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, pane in
                    row(pane, royal: index == 0, shown: pane === shown)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(_ pane: Ghostty.SurfaceView, royal: Bool, shown: Bool) -> some View {
        let waiting = canvas?.waits.order.contains(pane.id) == true
        let calling = waiting && !shown
        let tint = canvas?.model.card(card.id).flatMap { canvas?.zoneTint(of: $0.frame) }.map { Color(nsColor: $0) } ?? Self.noZone
        let ink = Color(nsColor: LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupText))
        let size: CGFloat = shown ? 12.5 : 11.5
        return HStack(spacing: 7) {
            if let agent = agents.agents[pane.id] ?? CardController.launchedAgent(pane.title) {
                AgentLogo(agent: agent, size: size + 1, ink: ink)
            }
            if let job = titles.rows[pane.id.uuidString]?.job {
                Text(job)
                    .font(PaneFont.mono(size, .bold))
                    .foregroundStyle(ink.opacity(shown || calling ? 1 : 0.7))
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(nsImage: OrcaBadgeArt.icon(royal ? .royal : .peasant, side: size + 3))
            Text(topic(of: pane, royal: royal))
                .font(PaneFont.mono(size, shown || calling ? .semibold : .regular))
                .foregroundStyle(ink.opacity(shown || calling ? 0.95 : 0.55))
                .lineLimit(1)
                .truncationMode(.tail)
            if let name = canvas?.agentName(of: pane.id) {
                Text(name)
                    .font(PaneFont.mono(size - 1))
                    .foregroundStyle(ink.opacity(0.4))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 7)
            }
            Spacer(minLength: 6)
            if waiting {
                Text("ready")
                    .font(PaneFont.mono(size - 1, .semibold))
                    .foregroundStyle(tint)
            }
        }
        .padding(.horizontal, CardHeaderContent.titleInset)
        .frame(height: shown ? OrcaStack.shownHeight : OrcaStack.rowHeight)
        .background(shown ? Color.white.opacity(0.06) : Color.black.opacity(0.18))
        .overlay(alignment: .bottom) {
            if shown { tint.frame(height: 2) }
        }
        .overlay {
            if calling {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(tint, lineWidth: 1.5)
                    .shadow(color: tint.opacity(0.6), radius: 6)
                    .padding(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// The row's title: the one its royal gave it, else its terminal's.
    private func topic(of pane: Ghostty.SurfaceView, royal: Bool) -> String {
        if royal, let title = card.titleOverride { return title }
        if let title = titles.rows[pane.id.uuidString]?.title { return title }
        let recap = RecapTitles.shared.titles[pane.id]
        return CardController.bareTopic(title: pane.title, claim: canvas?.featureClaims[pane.id]?.first, recap: recap)
    }
}

extension OrcaBadgeArt {
    private static var icons: [String: NSImage] = [:]

    /// The tier's drawing, upright, `side` points wide, for a row.
    @MainActor
    static func icon(_ tier: OrcaTier, side: CGFloat) -> NSImage {
        let key = "\(tier)-\(side)"
        if let icon = icons[key] { return icon }
        let icon = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            let transform = NSAffineTransform()
            transform.translateX(by: rect.midX, yBy: rect.midY)
            transform.scale(by: side / 64)
            transform.concat()
            draw(tier)
            return true
        }
        icons[key] = icon
        return icon
    }
}
#endif
