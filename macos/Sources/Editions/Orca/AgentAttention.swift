#if os(macOS)
import Foundation

/// Why a pane's agent stopped and waits for the owner: the `"wait"` an
/// `idle` message carries (src/cli/editions/orca/state.zig). Kept in
/// `ClaudeRuntime.waits` until the agent works again or exits, whether or
/// not the owner has looked.
enum PaneWait: String, Codable, Sendable, CaseIterable {
    /// It asks to run a tool (Claude's permission dialog).
    case permission
    /// It asks the owner something: AskUserQuestion, an MCP form.
    case question
    /// An API error ended its turn (StopFailure).
    case failed
    /// Its turn ended normally, or it was stopped.
    case finished

    /// Claude keeps the call it asks about on screen, so its action stays.
    var asksOwner: Bool { self == .permission || self == .question }

    /// The words the Ready overlay types.
    var readyText: String {
        switch self {
        case .permission: "Needs your OK"
        case .question: "Has a question"
        case .failed: "Failed"
        case .finished: "Ready for response"
        }
    }

    /// The word on a terminal notice: Orca's.
    var noticeLabel: String {
        switch self {
        case .permission: "Needs permission"
        case .question: "Needs input"
        case .failed: "Failed"
        case .finished: "Finished"
        }
    }
}

/// What a card's agent needs from the owner, for a status dot and a
/// zone's rollup. Cases are ordered by urgency: `rollup` takes the
/// greatest. A pane with no agent has none (`AgentAttention.of` is nil).
enum AgentAttention: Comparable, Sendable {
    /// Finished and seen, or nothing asked: nothing to do.
    case done
    /// Shows a light, but no hook said anything for `AgentStaleness.after`:
    /// maybe stuck, never taken for done.
    case quiet(since: Date)
    /// Working (Claude itself, or only its subagents and shells).
    case working
    /// A question, or a finished turn the owner hasn't seen.
    case needsYou
    /// An API error ended its turn.
    case failed
    /// Blocked on the owner's OK for a tool call.
    case needsPermission

    private var rank: Int {
        switch self {
        case .done: 0
        case .quiet: 1
        case .working: 2
        case .needsYou: 3
        case .failed: 4
        case .needsPermission: 5
        }
    }

    static func < (a: Self, b: Self) -> Bool {
        if a.rank != b.rank { return a.rank < b.rank }
        // Of two quiet panes, the one quiet longer.
        if case .quiet(let x) = a, case .quiet(let y) = b { return x > y }
        return false
    }

    /// One pane's attention from what `ClaudeRuntime` knows of it. Nil when
    /// no agent is known there (no light, no wait).
    static func of(phase: TracePhase, awaiting: Bool, wait: PaneWait?, quietSince: Date?) -> AgentAttention? {
        switch wait {
        case .permission: return .needsPermission
        case .failed: return .failed
        case .question: return .needsYou
        case .finished: return awaiting ? .needsYou : .done
        case nil: break
        }
        if phase.isOff { return awaiting ? .needsYou : nil }
        if let quietSince { return .quiet(since: quietSince) }
        return .working
    }

    /// A zone's (or any group's) attention: its most urgent pane's. Nil
    /// when none of them runs an agent.
    static func rollup(_ panes: some Sequence<AgentAttention>) -> AgentAttention? {
        panes.max()
    }
}
#endif
