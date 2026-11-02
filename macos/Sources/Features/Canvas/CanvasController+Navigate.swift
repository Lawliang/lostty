#if os(macOS)
import AppKit

extension CanvasController {
    /// The zoom changed (a pinch): once it holds still for a moment, the
    /// terminals re-render at it.
    func scheduleSettle() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleZoom() }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + CanvasZoom.settle, execute: work)
    }

    /// ⌃⌘J: the next pane waiting on you, round and round (Orca: needs
    /// permission first, then failed, then oldest wait): its card at 100%
    /// and the pane focused. Nothing, when none is.
    func jump() {
        let panes = Set(cards.flatMap { $0.surfaceTree.map(\.id) })
        guard let id = CanvasAttention.shared.next(after: focusedCard?.focusedSurface?.id, among: panes),
              let card = cards.first(where: { $0.surfaceTree.contains { $0.id == id } }),
              let surface = card.surfaceTree.first(where: { $0.id == id })
        else { return }
        if window?.isVisible != true { showWindow(nil) }
        zoom(to: card)
        card.focusSurface(surface)
    }

    /// ⌃⌥⌘ + arrows: focus the nearest terminal card that way, panning to
    /// show it.
    func moveFocus(_ direction: CanvasModel.Direction) {
        guard let from = focusedCard, let id = model.neighbor(of: from.id, direction, among: Set(cards.map(\.id))),
              let card = cards.first(where: { $0.id == id })
        else { return }
        reveal(card)
        focus(card)
    }
}
#endif
