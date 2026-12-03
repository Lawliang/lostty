#if os(macOS)
import AppKit

/// Orca: Discard. Lostty removes a worktree it made on its own only once
/// nothing in it can be lost; a race's losing entry, or work you gave up
/// on, needs an explicit way out. Discard, from a card's menu or the "Kept
/// wt-3" notice, asks first, then force-removes the worktree and deletes
/// its branch, unmerged commits and unsaved edits with it.
enum WorktreeDiscard {
    struct Target: Equatable {
        /// The worktree's top folder.
        let worktree: String
        /// The repo's main checkout, where git runs.
        let main: String
        let branch: String

        var repoName: String { (main as NSString).lastPathComponent }
    }

    /// The worktree Lostty made that holds `folder`; nil for anything else
    /// (a main checkout, a worktree made by hand). Blocking, but quick.
    static func target(for folder: String) -> Target? {
        guard let top = Git.run(["rev-parse", "--show-toplevel"], in: folder).map(trimmed),
              let common = Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: top).map(trimmed),
              common.hasSuffix("/.git") else { return nil }
        let main = String(common.dropLast("/.git".count))
        guard main != top, let branch = Git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: top).map(trimmed),
              WorktreeCleanup.isLostty(branch, in: top) else { return nil }
        return Target(worktree: top, main: main, branch: branch)
    }

    /// Removes the worktree and its branch; why not, if it couldn't.
    static func discard(_ target: Target) -> String? {
        guard let removed = ProcessRunner.run(
            Git.executable, ["-C", target.main, "worktree", "remove", "--force", target.worktree],
            environment: ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"], timeout: 60) else { return "git took too long." }
        guard removed.status == 0 else { return WorktreeMaker.reason(removed.stderr) }
        _ = Git.run(["branch", "-D", target.branch], in: target.main)
        return nil
    }

    /// Asks, discards off the main thread, then runs `done` (closing the
    /// card that was in it), or says why it couldn't.
    @MainActor
    static func confirmAndDiscard(_ target: Target, closesCard: Bool, done: @escaping @MainActor () -> Void = {}) {
        let alert = NSAlert()
        alert.messageText = "Discard \(target.branch) in \(target.repoName)?"
        alert.informativeText = "Its worktree and branch are deleted, with any commits not in main and any unsaved edits."
            + (closesCard ? " The card closes." : "") + " This can't be undone."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .critical
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            let failure = await Task.detached(priority: .userInitiated) { discard(target) }.value
            if let failure {
                let alert = NSAlert()
                alert.messageText = "Couldn't discard \(target.branch)"
                alert.informativeText = failure
                alert.runModal()
                return
            }
            LosttyNotifications.shared.dismiss(kind: .keptWorktree(branch: target.branch))
            done()
        }
    }

    /// "Discard Worktree…" for a card whose terminal is in a worktree
    /// Lostty made; nil otherwise.
    @MainActor
    static func menuItem(for card: CardController) -> NSMenuItem? {
        guard let pwd = card.focusedSurface?.pwd ?? card.surfaceTree.first(where: { _ in true })?.pwd,
              let target = target(for: pwd) else { return nil }
        let item = NSMenuItem(title: "Discard \(target.branch)…", action: #selector(DiscardMenuTarget.discard(_:)), keyEquivalent: "")
        item.target = DiscardMenuTarget.shared
        item.representedObject = DiscardMenuTarget.Pick(target: target, card: card)
        return item
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The card menu item's target.
@MainActor
final class DiscardMenuTarget: NSObject {
    static let shared = DiscardMenuTarget()

    final class Pick: NSObject {
        let target: WorktreeDiscard.Target
        weak var card: CardController?

        init(target: WorktreeDiscard.Target, card: CardController) {
            self.target = target
            self.card = card
        }
    }

    @objc func discard(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        WorktreeDiscard.confirmAndDiscard(pick.target, closesCard: true) { [weak card = pick.card] in
            card?.closeCard(confirm: false)
        }
    }
}
#endif
