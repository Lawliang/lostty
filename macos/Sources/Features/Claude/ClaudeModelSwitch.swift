#if os(macOS)
import AppKit
import LosttyRemote

/// The bar's model menu: the models each agent's own picker lists.
/// `ClaudeModelQueue` switches.
enum ClaudeModelSwitch {
    /// How long Codex's and Gemini's lists are kept: Gemini's asks Google.
    static let keepOthers: TimeInterval = 600
    @MainActor private static var others: [TerminalAgent: (models: [AgentModel], at: Date)] = [:]
    @MainActor private static var loading: Set<TerminalAgent> = []

    /// `agent`'s models for the menu. Codex's and Gemini's are read off
    /// the main thread (`TmuxRemote.agentModelsCommand`); until then, and
    /// when that lists none, the fallback.
    @MainActor
    static func menuModels(for agent: TerminalAgent, now: Date = Date()) -> [AgentModel] {
        if agent == .claude { return menuModels(now: now) }
        let kept = others[agent]
        if kept == nil || now.timeIntervalSince(kept!.at) >= keepOthers, loading.insert(agent).inserted {
            Task {
                let models = await Task.detached { listed(agent) }.value
                others[agent] = (models.isEmpty ? agent.fallbackModels : models, Date())
                loading.remove(agent)
                PaneAgentModels.shared.listsChanged()
            }
        }
        return kept?.models ?? agent.fallbackModels
    }

    /// What `agent`'s own listing prints, as the phone reads it.
    nonisolated static func listed(_ agent: TerminalAgent) -> [AgentModel] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", TmuxRemote.agentModelsCommand(agent)]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return TmuxRemote.parseAgentModels(String(bytes: data, encoding: .utf8) ?? "", for: agent).models
    }

    static let catalogFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/cache/model-catalog")

    /// How long the bar's menu keeps a reading of the catalog. SwiftUI
    /// builds the menu each time a bar draws, which is every few seconds
    /// on every card.
    static let keep: TimeInterval = 60
    @MainActor private static var kept: (models: [AgentModel], at: Date)?

    /// `models(in:)` of Claude's own catalog, read at most once a minute.
    @MainActor
    static func menuModels(now: Date = Date()) -> [AgentModel] {
        if let kept, now.timeIntervalSince(kept.at) < keep { return kept.models }
        let models = models()
        kept = (models, now)
        return models
    }

    /// The models in the newest `…-cc.json` catalog, in its order; Claude's
    /// aliases for each family's latest when there's none.
    static func models(in folder: URL = catalogFolder) -> [AgentModel] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.filter { $0.lastPathComponent.hasSuffix("-cc.json") }.max { modified($0) < modified($1) }
        let listed = newest.flatMap { try? Data(contentsOf: $0) }.map(models(fromCatalog:)) ?? []
        return listed.isEmpty ? TerminalAgent.claude.fallbackModels : listed
    }

    static func models(fromCatalog data: Data) -> [AgentModel] {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let catalog = root?["catalog"] as? [String: Any]
        let config = catalog?["config"] as? [String: Any]
        let entries = config?["models"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let id = entry["id"] as? String, AgentModel.isName(id), seen.insert(id).inserted else { return nil }
            let name = (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            return AgentModel(id: id, name: name)
        }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
}

/// Codex's and Gemini's model in each pane, as their hooks name it, or as
/// the bar last switched it. Claude's comes with its usage report.
@MainActor
final class PaneAgentModels: ObservableObject {
    struct Model: Equatable {
        let agent: TerminalAgent
        let id: String
    }

    static let shared = PaneAgentModels()

    @Published private(set) var models: [UUID: Model] = [:]
    /// The agent each pane's hooks say runs there, Claude included.
    @Published private(set) var agents: [UUID: TerminalAgent] = [:]
    /// Bumped when a model list loads, so the bar redraws with its names.
    @Published private(set) var lists = 0

    func seen(_ pane: UUID, _ agent: TerminalAgent, _ id: String) {
        guard agent != .claude, AgentModel.isName(id) else { return }
        let model = Model(agent: agent, id: id)
        if models[pane] != model { models[pane] = model }
    }

    func saw(_ pane: UUID, _ agent: TerminalAgent) {
        if agents[pane] != agent { agents[pane] = agent }
    }

    func forget(_ pane: UUID) {
        if models[pane] != nil { models[pane] = nil }
        if agents[pane] != nil { agents[pane] = nil }
    }

    func listsChanged() { lists += 1 }

    /// The model's name as its agent's list gives it, else its id.
    func name(_ model: Model) -> String {
        ClaudeModelSwitch.menuModels(for: model.agent).first { $0.id == model.id }?.name ?? model.id
    }
}

/// Model switches picked in the bar, by pane. Each waits until the pane's
/// agent is idle with its input box showing, then types `/model <id>`.
/// Text in Claude's box goes to Claude Code's stash (Ctrl+S) first, which
/// puts it back once the command is sent. Mid-conversation, Claude Code asks
/// "Switch model?" (its cache is lost); the owner chose the switch in the
/// bar, so Lostty answers with its preselected "Yes, switch to …". Codex and Gemini have no stash:
/// one typed line is cut (Ctrl+E, Ctrl+U) and pasted back after (Ctrl+Y);
/// more than one waits for the box to empty, as only a line comes back.
@MainActor
final class ClaudeModelQueue: ObservableObject {
    struct Switch: Equatable {
        let model: AgentModel
        let agent: TerminalAgent
    }

    struct Hands {
        /// Whether the pane's agent is idle; nil once the pane is gone.
        var idle: (UUID) -> Bool?
        var input: (UUID) -> TicketDelivery.Input
        var draft: (UUID, TerminalAgent) -> TicketDelivery.Draft
        /// Sends control keys, as Ghostty's `text:` action spells them.
        var keys: (UUID, String) -> Bool
        var type: (UUID, String) -> Bool
        /// Whether Claude Code shows its "Switch model?" question.
        var asksToSwitch: (UUID) -> Bool
        /// The switch was typed.
        var switched: (UUID, Switch) -> Void
        var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    }

    static let shared = ClaudeModelQueue(hands: .app)
    /// How often a waiting switch looks again.
    static let retry: TimeInterval = 1
    /// From the stash or cut to the command, so the box empties first.
    static let stashDelay: TimeInterval = 0.3
    /// From the command to pasting the cut line back: past its Return and
    /// the agent taking the command.
    static let pasteDelay: TimeInterval = 1.5

    static let stashKey = "\\x13"
    static let cutKeys = "\\x05\\x15"
    static let pasteKey = "\\x19"
    static let returnKey = "\\r"
    /// How often, and how many times, Lostty looks for Claude Code's
    /// "Switch model?" after typing the command.
    static let confirmDelay: TimeInterval = 0.1
    static let confirmTries = 40

    @Published private(set) var queued: [UUID: Switch] = [:]
    private let hands: Hands
    private var looking = false

    init(hands: Hands) {
        self.hands = hands
    }

    /// Switches the pane's `agent` to `model` now, or once it's free;
    /// picking the model it has drops a switch still waiting.
    func pick(_ model: AgentModel, in pane: UUID, agent: TerminalAgent = .claude, current: String) {
        guard AgentModel.isName(model.id) else { return }
        queued[pane] = model.name == current ? nil : Switch(model: model, agent: agent)
        trySwitches()
    }

    func cancel(_ pane: UUID) {
        queued[pane] = nil
    }

    func trySwitches() {
        for (pane, next) in queued {
            guard let idle = hands.idle(pane) else {
                queued[pane] = nil
                continue
            }
            guard idle else { continue }
            if trySwitch(next, in: pane) {
                queued[pane] = nil
                hands.switched(pane, next)
            }
        }
        guard !queued.isEmpty, !looking else { return }
        looking = true
        hands.schedule(Self.retry) { [weak self] in
            self?.looking = false
            self?.trySwitches()
        }
    }

    /// Whether the switch went in.
    private func trySwitch(_ next: Switch, in pane: UUID) -> Bool {
        let command = "/model \(next.model.id)"
        if next.agent == .claude {
            switch hands.input(pane) {
            case .none:
                return false
            case .empty:
                guard hands.type(pane, command) else { return false }
                confirmSoon(pane)
                return true
            case .typed:
                guard hands.keys(pane, Self.stashKey) else { return false }
                hands.schedule(Self.stashDelay) { [weak self, hands] in
                    if hands.type(pane, command) { self?.confirmSoon(pane) }
                }
                return true
            }
        }
        switch hands.draft(pane, next.agent) {
        case .none, .lines:
            return false
        case .empty:
            return hands.type(pane, command)
        case .line:
            guard hands.keys(pane, Self.cutKeys) else { return false }
            hands.schedule(Self.stashDelay) { [hands] in
                guard hands.type(pane, command) else { return }
                hands.schedule(Self.pasteDelay) { _ = hands.keys(pane, Self.pasteKey) }
            }
            return true
        }
    }

    /// Claude Code's "Switch model?" question, its yes still offered.
    static func asksToSwitch(in screen: String) -> Bool {
        screen.contains("Switch model?") && screen.contains("Yes, switch to")
    }

    /// Says yes to Claude Code's "Switch model?" if it asks, within a few
    /// seconds of the command.
    private func confirmSoon(_ pane: UUID, tries: Int = ClaudeModelQueue.confirmTries) {
        hands.schedule(Self.confirmDelay) { [weak self, hands] in
            if hands.asksToSwitch(pane) {
                _ = hands.keys(pane, Self.returnKey)
            } else if tries > 1 {
                self?.confirmSoon(pane, tries: tries - 1)
            }
        }
    }
}

@MainActor
extension ClaudeModelQueue.Hands {
    static var app: Self {
        @MainActor func screen(_ pane: UUID) -> String? {
            guard let view = PaneTyping.surface(pane) else { return nil }
            let pid = ProcessInfo.processInfo.processIdentifier
            let session = CanvasController.shared
                .flatMap { TmuxOwnership.showing(pane, ownedBy: pid, in: $0.tmuxSessions).first?.id }
            return TicketDelivery.screen(of: view, session: session)
        }
        return Self(
            idle: { pane in PaneTyping.surface(pane).map { _ in ClaudeRuntime.shared.phase(pane).isOff } },
            input: { pane in screen(pane).map(TicketDelivery.input(in:)) ?? .none },
            draft: { pane, agent in screen(pane).map { TicketDelivery.draft(in: $0, of: agent) } ?? .none },
            keys: { pane, keys in PaneTyping.surface(pane)?.surfaceModel?.perform(action: "text:" + keys) ?? false },
            type: { pane, text in PaneTyping.surface(pane).map { TicketDelivery.type(text, into: $0) } ?? false },
            asksToSwitch: { pane in screen(pane).map(ClaudeModelQueue.asksToSwitch(in:)) ?? false },
            switched: { pane, next in PaneAgentModels.shared.seen(pane, next.agent, next.model.id) },
            schedule: { delay, work in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
            })
    }
}
#endif
