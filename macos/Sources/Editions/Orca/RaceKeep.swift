#if os(macOS)
import AppKit

/// Keep This One, on a race card: that branch and card stay, and the race
/// is over; its zone stays too, an ordinary zone from then on. The other
/// entries are either discarded at once (worktree, branch and card, after
/// asking) or asked to close by Core's close check, their worktrees left
/// for a later Discard from the card's menu or the "Kept" notice.
enum RaceKeep {
    enum Answer {
        case discard, closeCheck, cancel
    }

    /// Keeps `branch` in race `id`, doing with the others what `ask`
    /// answers: nothing is deleted unless it says discard. `close` closes
    /// the cards of discarded entries; `closeCheck` runs Core's close check
    /// on the others' cards. Why each entry that couldn't be discarded
    /// wasn't.
    @MainActor
    static func keep(
        _ branch: String, in id: UUID, store: RaceStore, ask: ([Race.Runner]) -> Answer,
        close: ([UUID]) -> Void, closeCheck: ([UUID]) -> Void
    ) async -> [String] {
        guard let race = store.races.first(where: { $0.id == id }), race.kept == nil,
              race.runners.contains(where: { $0.branch == branch }) else { return [] }
        let losers = race.losers(keeping: branch)
        let answer = ask(losers)
        guard answer != .cancel else { return [] }
        store.update(id) { $0.kept = branch }
        guard answer == .discard else {
            closeCheck(losers.compactMap(\.pane))
            return []
        }
        let failed = await Task.detached(priority: .userInitiated) {
            losers.compactMap { loser -> (Race.Runner, String)? in
                // Gone already: nothing to delete.
                guard let target = WorktreeDiscard.target(for: loser.worktree) else { return nil }
                return WorktreeDiscard.discard(target).map { (loser, $0) }
            }
        }.value
        let stayed = Set(failed.map(\.0.branch))
        close(losers.filter { !stayed.contains($0.branch) }.compactMap(\.pane))
        store.update(id) { $0.runners.removeAll { $0.branch != branch && !stayed.contains($0.branch) } }
        return failed.map { "\($0.0.branch): \($0.1)" }
    }

    /// "Keep This One" for a card in a race that's still on; nil otherwise.
    @MainActor
    static func menuItem(for card: CardController) -> NSMenuItem? {
        guard let found = RaceStore.shared.runner(in: card.surfaceTree.map(\.id)),
              found.race.kept == nil, found.race.runners.count > 1 else { return nil }
        let item = NSMenuItem(title: "Keep This One", action: #selector(RaceMenuTarget.keep(_:)), keyEquivalent: "")
        item.target = RaceMenuTarget.shared
        item.representedObject = RaceMenuTarget.Pick(race: found.race.id, branch: found.runner.branch)
        return item
    }

    /// Asks what to do with `losers` once `branch` is kept.
    @MainActor
    static func ask(keeping branch: String, _ losers: [Race.Runner]) -> Answer {
        let names = ListFormatter.localizedString(byJoining: losers.map(\.branch))
        let alert = NSAlert()
        alert.messageText = "Keep \(branch)?"
        alert.informativeText = "Discard Others deletes \(names): their worktrees and branches, with their commits "
            + "and unsaved edits, and closes their cards. This can't be undone.\n\nAsk to Close asks their agents "
            + "whether they're done, as the trash button does. Their worktrees stay until you discard them."
        alert.addButton(withTitle: "Discard Others").hasDestructiveAction = true
        alert.addButton(withTitle: "Ask to Close")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .discard
        case .alertSecondButtonReturn: return .closeCheck
        default: return .cancel
        }
    }
}

/// The card menu item's target.
@MainActor
final class RaceMenuTarget: NSObject {
    static let shared = RaceMenuTarget()

    final class Pick: NSObject {
        let race: UUID
        let branch: String

        init(race: UUID, branch: String) {
            self.race = race
            self.branch = branch
        }
    }

    @objc func keep(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick, let canvas = CanvasController.shared else { return }
        func cards(_ panes: [UUID]) -> [CardController] {
            canvas.cards.filter { card in card.surfaceTree.contains { panes.contains($0.id) } }
        }
        Task {
            let failures = await RaceKeep.keep(
                pick.branch, in: pick.race, store: .shared,
                ask: { RaceKeep.ask(keeping: pick.branch, $0) },
                close: { panes in cards(panes).forEach { $0.closeCard(confirm: false) } },
                closeCheck: { panes in
                    guard let window = canvas.window else { return }
                    CanvasCloseCheck.shared.run(cards(panes), window: window)
                })
            guard !failures.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = "Couldn't discard every other entry"
            alert.informativeText = failures.joined(separator: "\n")
            alert.runModal()
        }
    }
}
#endif
