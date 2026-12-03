#if os(macOS)
import Foundation

/// Orca: a repo can say how a new worktree gets ready (install packages,
/// generate code) in an executable `.lostty/setup`. A new card runs it
/// where you can see it, as its first line, and starts its agent only if
/// it worked.
enum RepoSetup {
    static let script = ".lostty/setup"

    /// What a new card in `folder` types first: the setup (when `folder`
    /// has one) then `command`; nil when there's neither.
    static func firstLine(in folder: String, command: String?) -> String? {
        let hasSetup = FileManager.default.isExecutableFile(atPath: (folder as NSString).appendingPathComponent(script))
        guard hasSetup else { return command }
        return ["./" + script, command].compactMap { $0 }.joined(separator: " && ")
    }
}
#endif
