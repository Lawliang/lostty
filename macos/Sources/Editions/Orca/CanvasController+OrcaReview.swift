#if os(macOS)
import AppKit
import SwiftUI

/// The Orca edition's review cards on the canvas: a diff card ("Review
/// Changes" on a card) whose notes chip drags onto an agent, and a visual
/// card for a page an agent opens with `lostty +visual`. They're edition
/// items (`addEditionItem`), kept in OrcaCanvasItems, never in Core's save.
extension CanvasController {
    static let diffCardSize = CGSize(width: 820, height: 620)

    /// "Review Changes" in a terminal card's title bar menu: a diff card
    /// for its focused pane's folder.
    func orcaAddReviewItems(to menu: NSMenu, card: CardController) {
        let folder = (card.focusedSurface ?? card.surfaceTree.first { _ in true })?.pwd
        let item = OrcaMenuAction.item("Review Changes") { [weak self, weak card] in
            guard let self, let card, let folder else { return }
            orcaOpenDiff(folder: folder, beside: card)
        }
        item.isEnabled = folder != nil
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        // Orca: the owner sets a card's tier by hand.
        if let tier = orcaTierItem(for: card) { menu.insertItem(tier, at: 1) }
    }

    func orcaOpenDiff(folder: String, beside card: CardController) {
        let frame = Self.besideFrame(of: card.id, size: Self.diffCardSize, in: model, visible: scrollView.documentVisibleRect)
        let id = orcaAddDiff(OrcaCanvasItem(frame: frame, kind: .diff(folder: folder, notes: [])))
        zoom(toCard: id)
    }

    /// The LOSTTY_VISUAL user var from pane `pane`. A page already open
    /// comes forward reloaded, in its tab. Each terminal keeps one visual
    /// card: a new page from it opens as a tab there, so rounds on one
    /// topic don't leave stale cards behind. A terminal's first page opens
    /// in a card beside it.
    func orcaOpenVisual(_ path: String, from pane: UUID) {
        guard let page = OrcaVisual.page(path) else { return }
        let open = editionItems.values.compactMap { view in
            (view as? OrcaCardView).flatMap { card in (card.contents as? OrcaVisualTabs).map { (card, $0) } }
        }
        if let (card, tabs) = open.first(where: { $0.1.has(page) }) ?? open.first(where: { $0.1.pane == pane }) {
            tabs.show(page)
            bringToFront(card.id)
            return
        }
        let card = cards.first { $0.surfaceTree.contains { $0.id == pane } }
        let frame = card.map {
            Self.besideFrame(of: $0.id, size: OrcaVisual.newSize, in: model, visible: scrollView.documentVisibleRect)
        } ?? model.placement(size: OrcaVisual.newSize, in: scrollView.documentVisibleRect)
        orcaAddVisual(OrcaCanvasItem(frame: frame, kind: .visual(file: page.path, pane: pane.uuidString)))
    }

    /// The edition's cards as they were: a page since deleted stays shut.
    func orcaRestoreItems() {
        for item in OrcaCanvasItems.shared.saved() {
            switch item.kind {
            case .diff: orcaAddDiff(item)
            case .visual(let file, let tabs, _):
                if (tabs ?? [file]).contains(where: { OrcaVisual.page($0) != nil }) { orcaAddVisual(item) }
            }
        }
    }

    /// Beside card `id` (its zone growing to hold it), else in view.
    static func besideFrame(of id: UUID, size: CGSize, in model: CanvasModel, visible: CGRect) -> CGRect {
        guard let beside = model.placement(beside: id) else { return model.placement(size: size, in: visible) }
        return CGRect(origin: beside.origin, size: size)
    }

    // MARK: Diff cards

    @discardableResult
    private func orcaAddDiff(_ item: OrcaCanvasItem) -> UUID {
        guard case .diff(let folder, let notes) = item.kind else { return item.id }
        let review = OrcaDiffReview(folder: folder, notes: notes)
        let chip = OrcaNotesChip()
        let refresh = OrcaMenuAction.button(symbol: "arrow.clockwise", help: "Read the changes again") {
            Task { await review.refresh() }
        }
        let host = NSHostingView(rootView: OrcaDiffContent(review: review))
        let view = OrcaCardView(
            id: item.id, title: review.title, accessories: [chip, refresh], body: host, canvas: self
        ) { [weak self] in self?.orcaClose(item.id) }
        chip.dropped = { [weak self, weak review] point in
            guard let self, let review else { return }
            orcaDeliver(review, droppedAt: point)
        }
        let id = item.id
        review.changed = { [weak view, weak chip, weak review] in
            guard let review else { return }
            chip?.show(count: review.notes.notes.count, sending: review.notes.isSending)
            view?.title = review.title
            OrcaCanvasItems.shared.saveSoon()
        }
        chip.show(count: notes.count, sending: false)
        OrcaCanvasItems.shared.track(id) { [weak self, weak review] in
            guard let self, let review, let frame = model.card(id)?.frame else { return nil }
            return OrcaCanvasItem(id: id, frame: frame, kind: .diff(folder: review.folder, notes: review.notes.notes))
        }
        view.moved = { OrcaCanvasItems.shared.saveSoon() }
        addEditionItem(view, id: id, frame: item.frame)
        Task { await review.refresh() }
        return id
    }

    /// The notes chip let go at `screenPoint`: on a terminal card its agent
    /// is typed the notes (the pane under the point, else the card's
    /// focused one); on the canvas between cards a new Claude starts there
    /// with them. They stay until it's sure the agent took them.
    func orcaDeliver(_ review: OrcaDiffReview, droppedAt screenPoint: NSPoint) {
        guard let window, window.frame.contains(screenPoint) else { return }
        let inWindow = window.convertPoint(fromScreen: screenPoint)
        guard !floats(at: inWindow) else { return }
        let point = scrollView.document.convert(inWindow, from: nil)
        let target = OrcaNotesDrop.target(
            at: point, cards: model.cards.map { ($0.id, $0.frame) }, terminals: Set(cards.map(\.id)),
            visible: scrollView.documentVisibleRect)
        switch target {
        case .nowhere:
            return
        case .terminal(let id):
            guard let card = cards.first(where: { $0.id == id }),
                  let view = paneView(at: inWindow, in: card) ?? card.focusedSurface ?? card.surfaceTree.first(where: { _ in true }),
                  let message = review.beginSend() else { return }
            let agent = agentName(of: view.id) ?? "that agent"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let outcome = await OrcaTypist.shared.type(message, into: orcaPane(view))
                review.endSend(delivered: outcome == .sent, OrcaDiffReview.status(outcome, to: agent))
            }
        case .canvas:
            guard let message = review.beginSend() else { return }
            let beside = cards.first { $0.surfaceTree.contains { $0.pwd == review.folder } } ?? cards.first
            guard let pane = OrcaLaunch.claude(message, in: review.folder, beside: beside, at: point, canvas: self) else {
                review.endSend(delivered: false, "Couldn't open a new terminal. Your notes are kept.")
                return
            }
            Task { @MainActor in
                let started = await OrcaLaunch.turnStarts(in: pane)
                review.endSend(
                    delivered: started,
                    started ? "Sent to a new Claude." : "The new Claude didn't start on your notes. Your notes are kept.")
            }
        }
    }

    private func paneView(at inWindow: NSPoint, in card: CardController) -> Ghostty.SurfaceView? {
        var view = window?.contentView?.hitTest(inWindow)
        while let next = view, !(next is Ghostty.SurfaceView) { view = next.superview }
        guard let surface = view as? Ghostty.SurfaceView, card.surfaceTree.contains(surface) else { return nil }
        return surface
    }

    // MARK: Visual cards

    private func orcaAddVisual(_ item: OrcaCanvasItem) {
        guard case .visual(let file, let saved, let pane) = item.kind else { return }
        let pages = (saved ?? [file]).compactMap { OrcaVisual.page($0) }
        guard !pages.isEmpty else { return }
        let shown = pages.first { $0.path == file } ?? pages[pages.count - 1]
        let tabs = OrcaVisualTabs(pages: pages, shown: shown, pane: pane.flatMap(UUID.init(uuidString:)))
        let reload = OrcaMenuAction.button(symbol: "arrow.clockwise", help: "Load the page again") { [weak tabs] in
            tabs?.reloadShown()
        }
        let view = OrcaCardView(
            id: item.id, title: shown.lastPathComponent, accessories: [reload], body: tabs, canvas: self
        ) { [weak self] in self?.orcaClose(item.id) }
        let id = item.id
        tabs.changed = { [weak view, weak tabs] in
            guard let tabs else { return }
            view?.title = tabs.shown.lastPathComponent
            OrcaCanvasItems.shared.saveSoon()
        }
        OrcaCanvasItems.shared.track(id) { [weak self, weak tabs] in
            guard let self, let tabs, let frame = model.card(id)?.frame else { return nil }
            return OrcaCanvasItem(id: id, frame: frame, kind: .visual(
                file: tabs.shown.path, tabs: tabs.pages.map(\.path), pane: tabs.pane?.uuidString))
        }
        view.moved = { OrcaCanvasItems.shared.saveSoon() }
        addEditionItem(view, id: id, frame: item.frame)
    }

    private func orcaClose(_ id: UUID) {
        removeEditionItem(id)
        OrcaCanvasItems.shared.untrack(id)
    }
}

/// How the edition opens an agent: a card whose shell goes to the folder
/// and types the agent's command, as lostty-open-terminal does. The one
/// place to swap for `+open-terminal` once it lands.
@MainActor
enum OrcaLaunch {
    /// How long a new Claude has to start on its first message.
    static let startWait: TimeInterval = 90
    static let prompts = OrcaHarness.dataFolder.appendingPathComponent("prompts")

    /// A new Claude in `folder` whose first message is `message`; its pane.
    static func claude(
        _ message: String, in folder: String, beside card: CardController?, at point: CGPoint?, canvas: CanvasController
    ) -> UUID? {
        let file = prompts.appendingPathComponent("\(UUID().uuidString).md")
        do {
            try FileManager.default.createDirectory(at: prompts, withIntermediateDirectories: true)
            try message.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + startWait) { try? FileManager.default.removeItem(at: file) }
        return open(command(prompt: file.path), in: folder, beside: card, at: point, canvas: canvas)
    }

    /// A card running `command` in `folder`: beside `card` (else in view),
    /// then centered on `point` when given. Its pane.
    static func open(
        _ command: String, in folder: String, beside card: CardController?, at point: CGPoint?, canvas: CanvasController
    ) -> UUID? {
        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = folder
        config.initialInput = startLine(command, in: folder) + "\n"
        let made = card.map { canvas.newCard(beside: $0, baseConfig: config, folder: folder) }
            ?? canvas.newCard(baseConfig: config)
        if let point, let frame = canvas.model.card(made.card.id)?.frame {
            canvas.setFrame(
                CGRect(x: point.x - frame.width / 2, y: point.y - CardView.headerHeight / 2, width: frame.width, height: frame.height),
                of: made.card.id)
            canvas.cardFrameDidSettle()
        }
        return made.card.surfaceTree.first { _ in true }?.id
    }

    /// The card's first line: to the folder, whatever zone it starts in,
    /// then the command.
    static func startLine(_ command: String, in folder: String) -> String {
        "cd \(Ghostty.Shell.quote(folder)) && \(command)"
    }

    /// `claude "$(cat '<prompt>')"`: the message whole, whatever it holds.
    static func command(prompt path: String) -> String {
        "claude \"$(cat \(Ghostty.Shell.quote(path)))\""
    }

    /// Whether pane `pane`'s Claude starts a turn within `startWait`.
    static func turnStarts(in pane: UUID) async -> Bool {
        var started = !ClaudeRuntime.shared.phase(pane).isOff
        let watch = ClaudeRuntime.shared.$phases.sink { phases in
            if phases[pane] != nil { started = true }
        }
        var waited: TimeInterval = 0
        while !started, waited < startWait {
            try? await Task.sleep(for: .seconds(0.5))
            waited += 0.5
        }
        watch.cancel()
        return started
    }
}

/// A menu item or title bar button that runs a closure.
final class OrcaMenuAction: NSObject {
    private let run: () -> Void

    private init(_ run: @escaping () -> Void) {
        self.run = run
    }

    @objc private func fire() {
        run()
    }

    static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = OrcaMenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        return item
    }

    static func button(symbol: String, help: String, _ run: @escaping () -> Void) -> NSButton {
        let button = OrcaActionButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(), target: nil, action: nil)
        let action = OrcaMenuAction(run)
        button.held = action
        button.target = action
        button.action = #selector(fire)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = help
        return button
    }
}

private final class OrcaActionButton: NSButton {
    var held: AnyObject?

    override var fittingSize: NSSize { NSSize(width: 22, height: 22) }
}
#endif
