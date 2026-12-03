#if os(macOS)
import Foundation

/// Orca: a new worktree gets private copies of the files git ignores that
/// the repo needs to build (an engine build, installed packages), listed in
/// the main checkout's `.worktreeinclude` (gitignore patterns, as Claude
/// Code and Orca read it). Each is an APFS clone (`cp -c`), so it costs
/// next to nothing and a build in the worktree never writes into the main
/// checkout's copy. Only what git ignores: tracked files come with the
/// checkout, and untracked work stays where it is. Blocking.
enum WorktreeInclude {
    static let file = ".worktreeinclude"

    /// What it copied from `main` into `worktree`, relative to both.
    @discardableResult
    static func copy(from main: String, to worktree: String) -> [String] {
        let list = (main as NSString).appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: list),
              let listed = Git.run(
                  ["ls-files", "--others", "--ignored", "--exclude-from=\(list)", "--directory"], in: main, timeout: 30)
        else { return [] }
        let candidates = listed.split(separator: "\n").map(String.init)
        guard !candidates.isEmpty,
              let ignored = ProcessRunner.run(
                  Git.executable, ["-C", main, "check-ignore", "--stdin"], stdin: listed, timeout: 30)
        else { return [] }
        let gitIgnores = Set(ignored.stdout.split(separator: "\n").map(String.init))
        return candidates.filter(gitIgnores.contains).compactMap { path in
            let relative = path.hasSuffix("/") ? String(path.dropLast()) : path
            let target = (worktree as NSString).appendingPathComponent(relative)
            guard !FileManager.default.fileExists(atPath: target) else { return nil }
            try? FileManager.default.createDirectory(
                atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let source = (main as NSString).appendingPathComponent(relative)
            // Off APFS, or across volumes, a clone can't be made: a copy.
            for flags in [["-c", "-R"], ["-R"]] {
                if ProcessRunner.run("/bin/cp", flags + [source, target], timeout: 300)?.status == 0 { return relative }
                try? FileManager.default.removeItem(atPath: target)
            }
            return nil
        }
    }
}
#endif
