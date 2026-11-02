#if os(macOS)
import Foundation
import LosttyRemote
import Testing
@testable import Lostty

/// Races against real repos in a temporary folder: an "origin" (bare), the
/// "seed" it was made from, and a clone of it. The race store lives there
/// too, never in the app's own data.
@MainActor
struct OrcaRaceTests {
    let root: URL
    var origin: String { root.appendingPathComponent("origin.git").path }
    var clone: String { root.appendingPathComponent("app").path }
    var seed: String { root.appendingPathComponent("seed").path }
    var data: URL { root.appendingPathComponent("data") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-race-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main", seed], in: root.path)
        try "one\ntwo\nthree\n".write(toFile: seed + "/notes.txt", atomically: true, encoding: .utf8)
        try git(["add", "notes.txt"], in: seed)
        try commit("first", in: seed)
        try git(["clone", "-q", "--bare", seed, origin], in: root.path)
        try git(["clone", "-q", origin, clone], in: root.path)
    }

    @discardableResult
    private func git(_ args: [String], in dir: String) throws -> String {
        let result = try #require(ProcessRunner.run(Git.executable, ["-C", dir] + args, timeout: 20))
        #expect(result.status == 0, "git \(args.joined(separator: " ")): \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit(_ message: String, in dir: String) throws {
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", message], in: dir)
    }

    private func plan(_ agents: [TerminalAgent], prompt: String = "Fix the login bug") -> RacePlan {
        var plan = RacePlan()
        plan.prompt = prompt
        plan.folder = clone
        plan.rows = agents.map { RacePlan.Row(agent: $0) }
        return plan
    }

    /// A race of three made in the clone, each runner given a pane.
    private func race(in store: RaceStore) throws -> Race {
        var race = try RaceLaunch.makeWorktrees(plan([.claude, .codex, .claude])).get()
        for index in race.runners.indices { race.runners[index].pane = UUID() }
        store.add(race)
        return race
    }

    private func branchExists(_ name: String) -> Bool {
        Git.run(["show-ref", "--verify", "--quiet", "refs/heads/\(name)"], in: clone) != nil
    }

    @Test func everyEntryStartsFromOneCommitTheLatestMain() throws {
        // origin moved on since the clone last fetched.
        try commit("second", in: seed)
        try git(["push", "-q", origin, "main"], in: seed)
        let latest = try git(["rev-parse", "main"], in: seed)

        let race = try RaceLaunch.makeWorktrees(plan([.claude, .codex, .claude])).get()
        #expect(race.base == latest)
        #expect(race.repo == (try git(["rev-parse", "--show-toplevel"], in: clone)))
        #expect(race.runners.map(\.branch) == ["race-fix-the-login-bug-1", "race-fix-the-login-bug-2", "race-fix-the-login-bug-3"])
        #expect(race.runners.map(\.agent) == [.claude, .codex, .claude])
        for runner in race.runners {
            #expect(try git(["rev-parse", "HEAD"], in: runner.worktree) == latest)
            #expect(try git(["config", "--get", "branch.\(runner.branch).lostty-base"], in: clone) == latest)
        }
    }

    @Test func aPinnedBaseHoldsWhenOriginMovesOn() throws {
        let pinned = try git(["rev-parse", "origin/main"], in: clone)
        try commit("second", in: seed)
        try git(["push", "-q", origin, "main"], in: seed)

        let path = try WorktreeMaker.make(branch: "late-entry", in: clone, base: pinned).get()
        #expect(try git(["rev-parse", "HEAD"], in: path) == pinned)
        // Unpinned, the same moment starts from where origin is now.
        let free = try WorktreeMaker.make(branch: "unpinned", in: clone).get()
        #expect(try git(["rev-parse", "HEAD"], in: free) == git(["rev-parse", "main"], in: seed))
    }

    @Test func aRaceIsTwoToFiveAgentsWithAPromptAndARepo() {
        #expect(plan([.claude]).problem == .tooFew)
        #expect(plan(Array(repeating: .codex, count: 6)).problem == .tooMany)
        for count in RacePlan.sizes {
            #expect(plan(Array(repeating: .claude, count: count)).problem == nil)
        }
        #expect(plan([.claude, .codex], prompt: "  \n").problem == .noPrompt)
        var noFolder = plan([.claude, .codex])
        noFolder.folder = ""
        #expect(noFolder.problem == .noFolder)
        var badModel = plan([.claude, .codex])
        badModel.rows[1].model = "--dangerously-skip-permissions"
        #expect(badModel.problem == .badModel("--dangerously-skip-permissions"))
        badModel.rows[1].model = "gpt-5.5"
        #expect(badModel.problem == nil)
    }

    @Test func aRaceInAFolderThatIsntARepoSaysSo() throws {
        var notRepo = plan([.claude, .codex])
        notRepo.folder = data.path
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        #expect(throws: WorktreeMaker.Failure.self) { try RaceLaunch.makeWorktrees(notRepo).get() }
    }

    @Test func branchNamesTakeThePromptsWordsAndStepAroundTakenOnes() {
        let first = plan([.claude, .codex], prompt: "Make the canvas zoom feel smoother, please!")
        #expect(first.branches { _ in false } == ["race-make-the-canvas-zoom-1", "race-make-the-canvas-zoom-2"])
        #expect(first.branches { $0 == "race-make-the-canvas-zoom-2" } == ["race-make-the-canvas-zoom-2-1", "race-make-the-canvas-zoom-2-2"])
        #expect(plan([.claude, .codex], prompt: "日本語").branches { _ in false } == ["race-1", "race-2"])
        for name in first.branches(taken: { _ in false }) { #expect(BranchName.isValid(name)) }
    }

    @Test func theAgentStartsWithTheRacePromptAndThePermissionPicked() throws {
        let runner = Race.Runner(branch: "race-1", worktree: clone, agent: .claude, model: "opus")
        let prompt = URL(fileURLWithPath: "/tmp/p.md")
        #expect(RaceLaunch.firstLine(runner, permission: .full, prompt: prompt)
            == "claude --dangerously-skip-permissions --model opus \"$(cat '/tmp/p.md')\"")
        // No pick: the owner's own settings, no flag.
        #expect(RaceLaunch.firstLine(runner, permission: nil, prompt: prompt) == "claude --model opus \"$(cat '/tmp/p.md')\"")
    }

    @Test func theDiffCountsCommitsEditsAndNewFilesSinceTheBase() throws {
        let race = try RaceLaunch.makeWorktrees(plan([.claude, .codex])).get()
        let tree = race.runners[0].worktree
        #expect(RaceDiff.count(in: tree, from: race.base) == RaceDiff(added: 0, removed: 0))

        // Committed: "two" becomes "2", and a line is added.
        try "one\n2\nthree\nfour\n".write(toFile: tree + "/notes.txt", atomically: true, encoding: .utf8)
        try git(["add", "notes.txt"], in: tree)
        try commit("edit", in: tree)
        // Unsaved: one more line, and a new file of three (the last with no newline).
        try "one\n2\nthree\nfour\nfive\n".write(toFile: tree + "/notes.txt", atomically: true, encoding: .utf8)
        try "a\nb\nc".write(toFile: tree + "/new.txt", atomically: true, encoding: .utf8)
        // A new binary file has no lines.
        try Data([0, 1, 2, 10, 0]).write(to: URL(fileURLWithPath: tree + "/blob.bin"))

        let diff = try #require(RaceDiff.count(in: tree, from: race.base))
        #expect(diff == RaceDiff(added: 6, removed: 1))
        #expect(diff.label == "+6 −1")
        // The other entry, untouched, still reads nothing.
        #expect(RaceDiff.count(in: race.runners[1].worktree, from: race.base) == RaceDiff())
        #expect(RaceDiff.count(in: root.appendingPathComponent("gone").path, from: race.base) == nil)
    }

    @Test func keepAsksFirstAndCancelChangesNothing() async throws {
        let store = RaceStore(folder: data)
        let race = try race(in: store)
        var asked: [String] = []
        var closed: [UUID] = []
        let failures = await RaceKeep.keep(
            race.runners[1].branch, in: race.id, store: store,
            ask: { losers in
                asked = losers.map(\.branch)
                return .cancel
            },
            close: { closed += $0 }, closeCheck: { closed += $0 })
        #expect(failures.isEmpty)
        #expect(asked == [race.runners[0].branch, race.runners[2].branch])
        #expect(closed.isEmpty)
        #expect(store.races == [race])
        for runner in race.runners { #expect(FileManager.default.fileExists(atPath: runner.worktree)) }
    }

    @Test func keepWithACloseCheckDeletesNothing() async throws {
        let store = RaceStore(folder: data)
        let race = try race(in: store)
        let winner = race.runners[2]
        var checked: [UUID] = []
        var closed: [UUID] = []
        _ = await RaceKeep.keep(
            winner.branch, in: race.id, store: store, ask: { _ in .closeCheck },
            close: { closed += $0 }, closeCheck: { checked += $0 })
        #expect(checked == race.runners.prefix(2).compactMap(\.pane))
        #expect(closed.isEmpty)
        #expect(store.races.first?.kept == winner.branch)
        for runner in race.runners {
            #expect(FileManager.default.fileExists(atPath: runner.worktree))
            #expect(branchExists(runner.branch))
        }
        // Over: no second keep.
        var askedAgain = false
        _ = await RaceKeep.keep(
            race.runners[0].branch, in: race.id, store: store,
            ask: { _ in
                askedAgain = true
                return .discard
            },
            close: { _ in }, closeCheck: { _ in })
        #expect(!askedAgain)
    }

    @Test func keepWithDiscardRemovesOnlyTheOthers() async throws {
        let store = RaceStore(folder: data)
        let race = try race(in: store)
        let winner = race.runners[0]
        var closed: [UUID] = []
        let failures = await RaceKeep.keep(
            winner.branch, in: race.id, store: store, ask: { _ in .discard },
            close: { closed += $0 }, closeCheck: { _ in Issue.record("no close check after a discard") })
        #expect(failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: winner.worktree))
        #expect(branchExists(winner.branch))
        for loser in race.runners.dropFirst() {
            #expect(!FileManager.default.fileExists(atPath: loser.worktree))
            #expect(!branchExists(loser.branch))
        }
        #expect(closed == race.runners.dropFirst().compactMap(\.pane))
        #expect(store.races.first?.runners == [winner])
        #expect(store.races.first?.kept == winner.branch)
    }

    @Test func racesLiveInEditionDataAndAreSweptOnceGone() throws {
        let store = RaceStore(folder: data)
        let race = try race(in: store)
        _ = store.writePrompt(of: race)
        let other = Race(
            id: UUID(), prompt: "Other", repo: clone, base: race.base, zone: UUID(),
            runners: [Race.Runner(branch: "x", worktree: clone, agent: .codex, model: nil, pane: UUID())])
        store.add(other)
        #expect(RaceStore(folder: data).races == [race, other])
        #expect(FileManager.default.fileExists(atPath: data.appendingPathComponent("races.json").path))
        #expect(try String(contentsOf: store.promptFile(of: race.id), encoding: .utf8) == "Fix the login bug")

        // The second entry's worktree went (discarded); the other race's card closed.
        let open = Set(race.runners.compactMap(\.pane))
        store.sweep(open: open) { $0 != race.runners[1].worktree }
        let swept = RaceStore(folder: data).races
        #expect(swept.map(\.id) == [race.id])
        #expect(swept.first?.runners.map(\.branch) == [race.runners[0].branch, race.runners[2].branch])
        #expect(store.runner(in: [race.runners[2].pane!])?.runner == race.runners[2])
        #expect(store.runner(in: [UUID()]) == nil)

        // Every card closed: the race and its prompt go.
        store.sweep(open: [])
        #expect(RaceStore(folder: data).races.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.promptFile(of: race.id).path))
    }

    @Test func aRaceZoneHoldsItsCardsSideBySideClearOfEverythingElse() {
        var model = CanvasModel()
        let visible = CGRect(x: 50_000, y: 50_000, width: 2_000, height: 1_200)
        let middle = UUID()
        model.add(middle, frame: CGRect(x: 50_700, y: 50_400, width: 720, height: 500))
        let project = model.newZone(CGRect(x: 52_000, y: 49_000, width: 1_000, height: 1_000), parent: nil)
        let projectAdded = model.addZone(project)
        #expect(projectAdded)

        let layout = model.raceLayout(count: 4, in: visible)
        #expect(layout.cards.count == 4)
        #expect(layout.zone.minX >= 53_000)
        #expect(!layout.zone.intersects(model.card(middle)!.frame))
        let zone = model.newZone(layout.zone, parent: nil)
        let raceAdded = model.addZone(zone)
        #expect(raceAdded)
        for (index, frame) in layout.cards.enumerated() {
            #expect(model.zone(for: frame) == zone.id)
            #expect(frame.size == CanvasModel.newCardSize)
            if index > 0 { #expect(frame.minX == layout.cards[index - 1].maxX && frame.minY == layout.cards[0].minY) }
        }

        // An empty view: right where you're looking.
        let empty = CanvasModel().raceLayout(count: 2, in: visible)
        #expect(abs(empty.zone.midX - visible.midX) <= 1 && abs(empty.zone.midY - visible.midY) <= 1)
    }
}
#endif
