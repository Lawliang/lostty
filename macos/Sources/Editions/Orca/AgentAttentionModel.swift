#if os(macOS)
import Combine
import Foundation

/// Every pane's `AgentAttention`, kept current: what a card's status dot
/// and a zone's rollup read. Panes with no agent are missing.
///
///     AgentAttentionModel.shared.$byPane          // [UUID: AgentAttention]
///     AgentAttention.rollup(zonePanes.compactMap { model.byPane[$0] })
@MainActor
final class AgentAttentionModel: ObservableObject {
    static let shared = AgentAttentionModel()

    @Published private(set) var byPane: [UUID: AgentAttention] = [:]

    private var watcher: AnyCancellable?

    init(runtime: ClaudeRuntime = .shared, staleness: AgentStaleness = .shared) {
        watcher = runtime.$phases
            .combineLatest(runtime.$awaiting, runtime.$waits, staleness.$quiet)
            .sink { [weak self] phases, awaiting, waits, quiet in
                let next = Self.attention(phases: phases, awaiting: awaiting, waits: waits, quiet: quiet)
                if self?.byPane != next { self?.byPane = next }
            }
    }

    nonisolated static func attention(
        phases: [UUID: TracePhase], awaiting: Set<UUID>, waits: [UUID: PaneWait], quiet: [UUID: Date]
    ) -> [UUID: AgentAttention] {
        var result: [UUID: AgentAttention] = [:]
        for id in Set(phases.keys).union(awaiting).union(waits.keys) {
            result[id] = AgentAttention.of(
                phase: phases[id] ?? .off, awaiting: awaiting.contains(id), wait: waits[id], quietSince: quiet[id])
        }
        return result
    }
}
#endif
