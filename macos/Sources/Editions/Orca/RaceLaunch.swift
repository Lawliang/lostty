#if os(macOS)
import AppKit
import LosttyRemote

/// Starting a race: its worktrees, all made from one commit resolved once
/// (the latest main, freshly fetched), so every entry starts level even if
/// origin moves while they're made; then its zone and cards.
enum RaceLaunch {
    /// The race's worktrees, made off the main thread: the race with its
    /// runners (no cards yet), or why not. A failure part way removes what
    /// it made.
    static func makeWorktrees(_ plan: RacePlan, id: UUID = UUID()) -> Result<Race, WorktreeMaker.Failure> {
        let folder = (plan.folder as NSString).expandingTildeInPath
        guard let main = mainCheckout(of: folder) else {
            return .failure(.init(message: "\((folder as NSString).lastPathComponent) isn't a git repository."))
        }
        guard let base = Git.run(["rev-parse", "--verify", WorktreeMaker.fetchedBase(in: main) + "^{commit}"], in: main)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty else {
            return .failure(.init(message: "\((main as NSString).lastPathComponent) has no commit to start from."))
        }
        let branches = plan.branches { name in
            Git.run(["show-ref", "--verify", "--quiet", "refs/heads/\(name)"], in: main) != nil
                || FileManager.default.fileExists(atPath: "\(main)/\(WorktreeMaker.worktrees)/\(BranchName.folderName(name))")
        }
        var runners: [Race.Runner] = []
        for (row, branch) in zip(plan.rows, branches) {
            switch WorktreeMaker.make(branch: branch, in: main, base: base) {
            case .success(let path):
                runners.append(Race.Runner(branch: branch, worktree: path, agent: row.agent, model: row.model.isEmpty ? nil : row.model))
            case .failure(let failure):
                for made in runners { _ = WorktreeDiscard.discard(.init(worktree: made.worktree, main: main, branch: made.branch)) }
                return .failure(failure)
            }
        }
        return .success(Race(id: id, prompt: plan.prompt, repo: main, base: base, runners: runners))
    }

    /// The repo's main checkout, from any folder in it or its worktrees.
    static func mainCheckout(of folder: String) -> String? {
        guard let top = Git.run(["rev-parse", "--show-toplevel"], in: folder)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !top.isEmpty else { return nil }
        let common = Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: top)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "\(top)/.git"
        return common.hasSuffix("/.git") ? String(common.dropLast(5)) : top
    }

    /// What runner's card types first: the repo's setup, then its agent
    /// with the race's prompt.
    static func firstLine(_ runner: Race.Runner, permission: AgentPermission?, prompt: URL) -> String? {
        RepoSetup.firstLine(
            in: runner.worktree,
            command: runner.agent.commandLine([], model: runner.model, permission: permission, promptFile: prompt.path))
    }
}

extension CanvasModel {
    /// Where a race of `count` cards goes: a zone holding them in a row,
    /// below its label. In the middle of `visible` when that's clear of
    /// every card and zone, else right of everything on the canvas.
    func raceLayout(count: Int, in visible: CGRect) -> (zone: CGRect, cards: [CGRect]) {
        let card = Self.newCardSize
        let size = CGSize(
            width: CGFloat(count) * card.width + 2 * Self.zoneMargin,
            height: card.height + Self.projectLabelBand + Self.zoneMargin)
        var zone = CGRect(
            x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
            width: size.width, height: size.height)
        let taken = cards.map(\.frame) + zones.map(\.frame)
        // Sharing an edge isn't covering.
        if taken.contains(where: { $0.intersection(zone).width > 0 && $0.intersection(zone).height > 0 }) {
            let right = taken.map(\.maxX).max() ?? 0
            zone.origin.x = right + Self.zoneMargin
        }
        zone.origin.x = min(max(zone.minX, 0), Self.size - zone.width)
        zone.origin.y = min(max(zone.minY, 0), Self.size - zone.height)
        let cards = (0..<count).map { index in
            CGRect(
                x: zone.minX + Self.zoneMargin + CGFloat(index) * card.width, y: zone.minY + Self.projectLabelBand,
                width: card.width, height: card.height)
        }
        return (zone, cards)
    }
}

extension CanvasController {
    /// Opens `race` on the canvas: its zone (named after the prompt, in the
    /// repo's folder), and a card per runner in its worktree, typing its
    /// agent's command. Cards a race opened can't open more (SpawnCap).
    /// The race, with its zone and panes, goes in the race store.
    func openRace(_ race: Race, permission: AgentPermission?) {
        var race = race
        let layout = model.raceLayout(count: race.runners.count, in: scrollView.documentVisibleRect)
        addZone(layout.zone, parent: nil)
        let zone = model.zones.first { $0.frame == layout.zone && $0.parent == nil }?.id
        if let zone {
            updateZone(zone) {
                $0.name = race.zoneName
                $0.folder = race.repo
            }
        }
        let prompt = RaceStore.shared.writePrompt(of: race)
        for (index, frame) in layout.cards.enumerated() {
            var config = Ghostty.SurfaceConfiguration()
            config.workingDirectory = race.runners[index].worktree
            if let line = RaceLaunch.firstLine(race.runners[index], permission: permission, prompt: prompt) {
                config.initialInput = line + "\n"
            }
            let card = newCard(at: frame, zone: zone, baseConfig: config, folder: race.runners[index].worktree).card
            race.runners[index].pane = card.surfaceTree.first { _ in true }?.id
        }
        race.zone = zone
        let open = Set(LastSessionStore.openPanes())
        for pane in race.runners.compactMap(\.pane) {
            SpawnCap.shared.record(child: pane, parent: "race:\(race.id.uuidString)", open: Set(open.map(\.uuidString)))
        }
        RaceStore.shared.sweep(open: open)
        RaceStore.shared.add(race)
        if let zone { zoomToZone(zone) }
    }

    /// Where the Race sheet starts: the folder of the zone you're working
    /// in, else of the card you're on, else of the zone in the middle of
    /// the view.
    var raceFolder: String {
        let card = workingCard
        let zone = card.flatMap { model.card($0.id) }.flatMap { model.zone(for: $0.frame) }
            ?? model.newCardZone(last: nil, in: scrollView.documentVisibleRect)
        return zone.flatMap { model.startFolder(ofZone: $0) }
            ?? card?.focusedSurface?.pwd
            ?? ""
    }
}
#endif
