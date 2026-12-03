#if os(macOS)
import Combine
import Foundation
import LosttyRemote

/// Orca: Race ×N. One prompt goes to several agents at once, each on its
/// own branch made from one pinned commit, side by side in a zone of their
/// own; you keep the best and throw the rest away. A race lives in edition
/// data (`races.json`), never in Core's canvas save or zone files: to Core
/// its zone is an ordinary one.
struct Race: Codable, Equatable, Identifiable {
    struct Runner: Codable, Equatable {
        let branch: String
        let worktree: String
        let agent: TerminalAgent
        let model: String?
        /// The card's pane, once it's open.
        var pane: UUID?
    }

    let id: UUID
    let prompt: String
    /// The repo's main checkout.
    let repo: String
    /// The commit every runner started from.
    let base: String
    var zone: UUID?
    var runners: [Runner]
    /// The branch kept: the race is over.
    var kept: String?

    /// The runners other than `branch`'s.
    func losers(keeping branch: String) -> [Runner] {
        runners.filter { $0.branch != branch }
    }

    /// The zone's name: "Race · " and the prompt's first line, shortened.
    var zoneName: String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return "Race · " + (trimmed.count > 40 ? trimmed.prefix(39) + "…" : trimmed)
    }
}

/// What the Race sheet asks for: a prompt, a repo, 2 to 5 agents with
/// their models, and how freely they act (nil: as the owner's own
/// settings say).
struct RacePlan: Equatable {
    struct Row: Equatable, Identifiable {
        var id = UUID()
        var agent: TerminalAgent
        /// "": the agent's own default.
        var model = ""
    }

    enum Problem: Equatable {
        case noPrompt, noFolder, tooFew, tooMany, badModel(String)

        var message: String {
            switch self {
            case .noPrompt: "Write the prompt every agent gets."
            case .noFolder: "Pick the repo to race in."
            case .tooFew: "A race needs at least \(RacePlan.sizes.lowerBound) agents."
            case .tooMany: "A race takes at most \(RacePlan.sizes.upperBound) agents."
            case .badModel(let model): "\"\(model)\" isn't a model name."
            }
        }
    }

    static let sizes = 2...5

    var prompt = ""
    var folder = ""
    var rows = [Row(agent: .claude), Row(agent: .codex)]
    var permission: AgentPermission?

    /// Why it can't start yet; nil when it can (the repo itself is checked
    /// when its worktrees are made).
    var problem: Problem? {
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noPrompt }
        if folder.trimmingCharacters(in: .whitespaces).isEmpty { return .noFolder }
        if rows.count < Self.sizes.lowerBound { return .tooFew }
        if rows.count > Self.sizes.upperBound { return .tooMany }
        if let bad = rows.first(where: { !$0.model.isEmpty && !AgentModel.isName($0.model) }) { return .badModel(bad.model) }
        return nil
    }

    /// One branch per row, `race-<words of the prompt>-<n>`, none of them
    /// `taken` (a branch or worktree folder already there): the whole set
    /// moves on to `-2-<n>` and so on until all are free.
    func branches(taken: (String) -> Bool) -> [String] {
        let words = prompt.lowercased()
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .prefix(4)
        var slug = "race"
        for word in words where slug.count + word.count < 28 { slug += "-" + word }
        for round in 1... {
            let stem = round == 1 ? slug : "\(slug)-\(round)"
            let names = rows.indices.map { "\(stem)-\($0 + 1)" }
            if !names.contains(where: taken) { return names }
        }
        return []
    }
}

/// The races on the canvas, in `races.json`.
@MainActor
final class RaceStore: ObservableObject {
    static let shared = RaceStore(folder: OrcaData.folder)

    @Published private(set) var races: [Race]
    private let url: URL
    /// Each race's prompt, which its agents start by reading.
    let prompts: URL

    init(folder: URL) {
        url = folder.appendingPathComponent("races.json")
        prompts = folder.appendingPathComponent("races", isDirectory: true)
        races = (try? JSONDecoder().decode([Race].self, from: Data(contentsOf: url))) ?? []
    }

    func promptFile(of id: UUID) -> URL {
        prompts.appendingPathComponent("\(id.uuidString).md")
    }

    /// Saves `race`'s prompt for its agents to start with.
    func writePrompt(of race: Race) -> URL {
        let file = promptFile(of: race.id)
        try? FileManager.default.createDirectory(at: prompts, withIntermediateDirectories: true)
        try? race.prompt.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// The race and runner on the card holding `panes`.
    func runner(in panes: some Sequence<UUID>) -> (race: Race, runner: Race.Runner)? {
        let panes = Set(panes)
        for race in races {
            if let runner = race.runners.first(where: { $0.pane.map(panes.contains) == true }) { return (race, runner) }
        }
        return nil
    }

    func add(_ race: Race) {
        races.append(race)
        save()
    }

    func update(_ id: UUID, _ change: (inout Race) -> Void) {
        guard let index = races.firstIndex(where: { $0.id == id }) else { return }
        change(&races[index])
        save()
    }

    /// Forgets runners whose worktree is gone (discarded, or cleaned up
    /// once merged), then races left with no runner or no open card, and
    /// their prompts.
    func sweep(open: Set<UUID>, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        var kept: [Race] = []
        for var race in races {
            race.runners = race.runners.filter { exists($0.worktree) }
            if race.runners.contains(where: { $0.pane.map(open.contains) == true }) {
                kept.append(race)
            } else {
                try? FileManager.default.removeItem(at: promptFile(of: race.id))
            }
        }
        guard kept != races else { return }
        races = kept
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(races).write(to: url, options: .atomic)
    }
}
#endif
