#if os(macOS)
import AppKit
import LosttyRemote

/// The bar's model menu: the models Claude Code's own picker lists.
/// `ClaudeModelQueue` switches.
enum ClaudeModelSwitch {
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

/// Model switches picked in the bar, by pane. Each waits until the pane's
/// Claude is idle with its input box showing, then types `/model <id>`.
/// Text already in the box goes to Claude Code's stash (Ctrl+S) first,
/// which puts it back in the box once the command is sent.
@MainActor
final class ClaudeModelQueue: ObservableObject {
    struct Hands {
        /// Whether the pane's Claude is idle; nil once the pane is gone.
        var idle: (UUID) -> Bool?
        var input: (UUID) -> TicketDelivery.Input
        var stash: (UUID) -> Bool
        var type: (UUID, String) -> Bool
        var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    }

    static let shared = ClaudeModelQueue(hands: .app)
    /// How often a waiting switch looks again.
    static let retry: TimeInterval = 1
    /// From the stash to the command, so Claude Code empties the box first.
    static let stashDelay: TimeInterval = 0.3

    @Published private(set) var queued: [UUID: AgentModel] = [:]
    private let hands: Hands
    private var looking = false

    init(hands: Hands) {
        self.hands = hands
    }

    /// Switches the pane to `model` now, or once Claude is free; picking
    /// the model it has drops a switch still waiting.
    func pick(_ model: AgentModel, in pane: UUID, current: String) {
        guard AgentModel.isName(model.id) else { return }
        queued[pane] = model.name == current ? nil : model
        trySwitches()
    }

    func cancel(_ pane: UUID) {
        queued[pane] = nil
    }

    func trySwitches() {
        for (pane, model) in queued {
            guard let idle = hands.idle(pane) else {
                queued[pane] = nil
                continue
            }
            guard idle else { continue }
            let command = "/model \(model.id)"
            switch hands.input(pane) {
            case .none:
                continue
            case .empty:
                if hands.type(pane, command) { queued[pane] = nil }
            case .typed:
                guard hands.stash(pane) else { continue }
                queued[pane] = nil
                hands.schedule(Self.stashDelay) { [hands] in _ = hands.type(pane, command) }
            }
        }
        guard !queued.isEmpty, !looking else { return }
        looking = true
        hands.schedule(Self.retry) { [weak self] in
            self?.looking = false
            self?.trySwitches()
        }
    }
}

@MainActor
extension ClaudeModelQueue.Hands {
    static var app: Self {
        Self(
            idle: { pane in PaneTyping.surface(pane).map { _ in ClaudeRuntime.shared.phase(pane).isOff } },
            input: { pane in
                guard let view = PaneTyping.surface(pane) else { return .none }
                let pid = ProcessInfo.processInfo.processIdentifier
                let session = CanvasController.shared
                    .flatMap { TmuxOwnership.showing(pane, ownedBy: pid, in: $0.tmuxSessions).first?.id }
                return TicketDelivery.input(in: TicketDelivery.screen(of: view, session: session))
            },
            // Ctrl+S as a key, the byte Claude Code reads as "stash".
            stash: { pane in PaneTyping.surface(pane)?.surfaceModel?.perform(action: "text:\\x13") ?? false },
            type: { pane, text in PaneTyping.surface(pane).map { TicketDelivery.type(text, into: $0) } ?? false },
            schedule: { delay, work in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
            })
    }
}
#endif
