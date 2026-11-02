#if os(macOS)
import Combine
import Foundation

/// Lights nobody has vouched for lately. A pane whose light runs (Claude
/// or only its subagents) with no hook and no working line for `after`
/// is quiet: it shows "no update in 34m" and a dimmed light, and is never
/// taken for done, since silence proves nothing. Covers a lost
/// SubagentStop that would keep the bottom-edge light running forever.
@MainActor
final class AgentStaleness: ObservableObject {
    static let shared = AgentStaleness()
    static let after: TimeInterval = 30 * 60

    /// Quiet panes, each with when it was last heard from.
    @Published private(set) var quiet: [UUID: Date] = [:]

    private var watchers: Set<AnyCancellable> = []
    private var timer: Timer?

    func start(runtime: ClaudeRuntime = .shared) {
        guard watchers.isEmpty else { return }
        // Hooks change these; a quiet pane wakes with them.
        runtime.$phases.map { _ in () }
            .merge(with: runtime.$actions.map { _ in () }, runtime.$waits.map { _ in () })
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.refresh(runtime) }
            .store(in: &watchers)
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(runtime) }
        }
    }

    private func refresh(_ runtime: ClaudeRuntime) {
        let next = Self.quiet(phases: runtime.phases, heard: runtime.heard, now: Date())
        if next != quiet { quiet = next }
    }

    /// The panes with a light and nothing heard for `after`, each with when
    /// it last was (its light's start, when nothing was heard at all).
    nonisolated static func quiet(phases: [UUID: TracePhase], heard: [UUID: Date], now: Date) -> [UUID: Date] {
        var result: [UUID: Date] = [:]
        for (id, phase) in phases {
            guard case .racing(let since, _) = phase else { continue }
            let last = heard[id] ?? since
            if now.timeIntervalSince(last) >= after { result[id] = last }
        }
        return result
    }

    /// "no update in 34m", "no update in 3h".
    nonisolated static func label(since: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        return minutes < 120 ? "no update in \(minutes)m" : "no update in \(minutes / 60)h"
    }
}
#endif
