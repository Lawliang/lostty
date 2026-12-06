#if os(macOS)
import Foundation

/// A new project folder's git repo and its private GitHub repo, made with
/// GitHub's own `gh` and whoever it's signed in as. Blocking: call it off
/// the main thread.
enum NewProjectRepo {
    struct Failure: Error, Equatable, Sendable { let message: String }

    static var gh: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", NSHomeDirectory() + "/.local/bin/gh"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// nil once `folder` has a first commit and a private GitHub repo with
    /// it, named after the folder, as `origin`. After a failure, running it
    /// again picks up where it stopped.
    static func make(in folder: String, gh: String? = Self.gh) -> Failure? {
        // A commit, empty: worktrees need one to start from.
        var steps = [["init", "--quiet", "-b", "main"]]
        if git(["rev-parse", "--verify", "--quiet", "HEAD"], in: folder)?.status != 0 {
            steps.append(["commit", "--quiet", "--allow-empty", "-m", "Initial commit"])
        }
        for step in steps {
            let result = git(step, in: folder)
            if result?.status != 0 { return failure("Git couldn't be set up", result) }
        }
        if git(["remote", "get-url", "origin"], in: folder)?.status == 0 {
            let pushed = git(["push", "--quiet", "-u", "origin", "HEAD"], in: folder, timeout: 60)
            return pushed?.status == 0 ? nil : failure("Git is set up, but the push to GitHub failed", pushed)
        }
        guard let gh else {
            return Failure(message: "Git is set up, but GitHub's gh tool isn't installed (brew install gh).")
        }
        let name = (folder as NSString).lastPathComponent
        let created = run(gh, ["repo", "create", "--private", "--source", folder, "--remote", "origin", "--push", "--", name],
                          timeout: 60)
        return created?.status == 0 ? nil : failure("Git is set up, but the GitHub repo isn't", created)
    }

    private static func failure(_ what: String, _ result: ProcessResult?) -> Failure {
        guard let result else { return Failure(message: "\(what): it took too long.") }
        return Failure(message: "\(what): \(WorktreeMaker.reason(result.stderr))")
    }

    private static func git(_ args: [String], in folder: String, timeout: TimeInterval = 10) -> ProcessResult? {
        run(Git.executable, ["-C", folder] + args, timeout: timeout)
    }

    /// gh runs git, and an app opened from Finder has no Homebrew in its PATH.
    private static func run(_ executable: String, _ args: [String], timeout: TimeInterval) -> ProcessResult? {
        ProcessRunner.run(
            executable, args,
            environment: [
                "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                "GIT_TERMINAL_PROMPT": "0", "GH_PROMPT_DISABLED": "1", "LC_ALL": "C",
            ],
            timeout: timeout)
    }
}
#endif
