#if os(macOS)
import SwiftUI

/// "no update in 34m" in a pane's bottom-left corner while its light is
/// quiet (`AgentStaleness`); its light dims meanwhile (`ClaudeTraceLayer`).
struct OrcaQuietBadge: View {
    let surfaceID: UUID
    @ObservedObject private var staleness = AgentStaleness.shared

    var body: some View {
        if let since = staleness.quiet[surfaceID] {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(AgentStaleness.label(since: since, now: context.date))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .allowsHitTesting(false)
        }
    }
}

/// The Orca edition's agent-state services, started once at launch
/// outside the test host.
enum OrcaAgentState {
    @MainActor static func start() {
        OrcaHookSeed.shared.start()
        AgentStaleness.shared.start()
        OrcaNotices.shared.start()
    }
}
#endif
