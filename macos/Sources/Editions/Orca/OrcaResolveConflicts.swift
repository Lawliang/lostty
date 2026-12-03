#if os(macOS)
import SwiftUI

/// In an expanded Branches row whose worktree git paused: what's paused,
/// and the button that types Orca's resolve-conflicts prompt into the
/// worktree's card.
struct OrcaResolveConflicts: View {
    let paused: PausedWorktree
    let sessions: [BranchSession]
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.summary(paused.pause))
                .font(.system(size: 11))
                .foregroundStyle(LosttyTheme.warning)
            Button(paused.pause.conflicts.isEmpty ? "Finish the \(paused.pause.operation.rawValue)" : "Resolve conflicts") {
                result = OrcaConflicts.message(OrcaConflicts.deliver(paused.pause, worktree: paused.path, sessions: sessions))
            }
            .controlSize(.small)
            .help("Type a careful resolve-conflicts prompt into the Claude in this worktree")
            if let result {
                Text(result).font(.system(size: 11)).foregroundStyle(LosttyTheme.textSecondary)
            }
        }
    }

    /// "Merge paused: 2 files in conflict", "Rebase paused".
    static func summary(_ pause: GitPause) -> String {
        let op = pause.operation.rawValue.prefix(1).uppercased() + pause.operation.rawValue.dropFirst()
        let count = pause.conflicts.count
        return count == 0 ? "\(op) paused" : "\(op) paused: \(count) \(count == 1 ? "file" : "files") in conflict"
    }
}
#endif
