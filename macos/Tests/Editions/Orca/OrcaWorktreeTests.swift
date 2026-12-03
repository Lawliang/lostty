#if os(macOS)
import Foundation
import Testing
@testable import Lostty

/// Real repos in a temporary folder: an "origin" (bare) and a clone of it,
/// or a repo with no origin at all.
struct OrcaWorktreeTests {
    let root: URL
    var origin: String { root.appendingPathComponent("origin.git").path }
    var clone: String { root.appendingPathComponent("app").path }
    var seed: String { root.appendingPathComponent("seed").path }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-worktree-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main", seed], in: root.path)
        try "hi\n".write(toFile: seed + "/README", atomically: true, encoding: .utf8)
        try "zig-out/\n/*.xcframework\nbuild/\n".write(toFile: seed + "/.gitignore", atomically: true, encoding: .utf8)
        try "zig-out\n# the engine\n*.xcframework\nnot-here\n".write(
            toFile: seed + "/.worktreeinclude", atomically: true, encoding: .utf8)
        try git(["add", "README", ".gitignore", ".worktreeinclude"], in: seed)
        try commit("first", in: seed)
        try git(["clone", "-q", "--bare", seed, origin], in: root.path)
        try git(["clone", "-q", origin, clone], in: root.path)
    }

    @discardableResult
    private func git(_ args: [String], in dir: String) throws -> String {
        let result = try #require(ProcessRunner.run(Git.executable, ["-C", dir] + args, timeout: 20))
        #expect(result.status == 0, "git \(args.joined(separator: " ")): \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit(_ message: String, in dir: String) throws {
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", message], in: dir)
    }

    private func config(_ key: String, in dir: String) -> String? {
        Git.run(["config", "--get", key], in: dir)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func ignoredFilesListedInWorktreeIncludeAreCopiedIn() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: clone + "/zig-out/bin", withIntermediateDirectories: true)
        try "engine".write(toFile: clone + "/zig-out/bin/lostty", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: clone + "/GhosttyKit.xcframework", withIntermediateDirectories: true)
        try "kit".write(toFile: clone + "/GhosttyKit.xcframework/Info.plist", atomically: true, encoding: .utf8)
        // Ignored but not listed, and listed but not ignored: neither comes.
        try fm.createDirectory(atPath: clone + "/build", withIntermediateDirectories: true)
        try "x".write(toFile: clone + "/build/out", atomically: true, encoding: .utf8)
        try "draft".write(toFile: clone + "/not-here", atomically: true, encoding: .utf8)

        let path = try WorktreeMaker.make(branch: "feature", in: clone).get()
        #expect(try String(contentsOfFile: path + "/zig-out/bin/lostty", encoding: .utf8) == "engine")
        #expect(try String(contentsOfFile: path + "/GhosttyKit.xcframework/Info.plist", encoding: .utf8) == "kit")
        #expect(!fm.fileExists(atPath: path + "/build"))
        #expect(!fm.fileExists(atPath: path + "/not-here"))
        // A copy, not a link: a build in the worktree leaves the main checkout's alone.
        try "rebuilt".write(toFile: path + "/zig-out/bin/lostty", atomically: true, encoding: .utf8)
        #expect(try String(contentsOfFile: clone + "/zig-out/bin/lostty", encoding: .utf8) == "engine")
        #expect(try git(["status", "--porcelain"], in: path).isEmpty)
    }

    @Test func everyNewBranchRecordsItsBaseAndANamedOneKeepsItsName() throws {
        let named = try WorktreeMaker.make(branch: "race-opus", in: clone).get()
        let start = try git(["rev-parse", "origin/main"], in: clone)
        #expect(config("branch.race-opus.lostty-base", in: clone) == start)
        #expect(config("branch.race-opus.lostty-made", in: clone) == "true")
        #expect(config("branch.race-opus.lostty-keep-name", in: clone) == "true")
        #expect(try git(["rev-parse", "HEAD"], in: named) == start)

        let repo = try #require(NewWindowRepo.read(pwd: clone))
        _ = try NewWindowRepo.addPlaceholderWorktree(repo).get()
        #expect(config("branch.wt-1.lostty-base", in: clone) == start)
        #expect(config("branch.wt-1.lostty-keep-name", in: clone) == nil)

        // A branch that was already there isn't Lostty's: nothing recorded.
        try git(["branch", "mine", "main"], in: clone)
        _ = try WorktreeMaker.make(branch: "mine", in: clone).get()
        #expect(config("branch.mine.lostty-base", in: clone) == nil)
    }

    @Test func theBaseIsOriginsDefaultBranchFetchedJustNow() throws {
        try git(["checkout", "-qb", "elsewhere"], in: clone)
        try commit("only here", in: clone)
        // origin moves on after the clone last fetched.
        try commit("second", in: seed)
        try git(["push", "-q", origin, "main"], in: seed)
        #expect(WorktreeMaker.fetchedBase(in: clone) == "origin/main")
        #expect(try git(["rev-parse", "origin/main"], in: clone) == git(["rev-parse", "main"], in: seed))
    }

    @Test func withNoOriginTheBaseIsTheLocalMainNotWhatsCheckedOut() throws {
        try git(["checkout", "-qb", "feature"], in: seed)
        try commit("feature work", in: seed)
        #expect(WorktreeMaker.fetchedBase(in: seed) == "main")
        let path = try WorktreeMaker.make(branch: "fresh", in: seed).get()
        #expect(try git(["rev-parse", "HEAD"], in: path) == git(["rev-parse", "main"], in: seed))
        // master when there's no main.
        let other = root.appendingPathComponent("other").path
        try git(["init", "-q", "-b", "master", other], in: root.path)
        try commit("first", in: other)
        try git(["checkout", "-qb", "topic"], in: other)
        #expect(WorktreeMaker.fetchedBase(in: other) == "master")
    }
}
#endif
