#if os(macOS)
import Foundation
import LosttyRemote
import Testing
@testable import Lostty

struct OrcaResumeFlagsTests {
    @Test func aResumedClaudeKeepsItsModelAndPermissionNotItsPrompt() {
        let argv = ["claude", "--model", "opus", "--permission-mode=acceptEdits", "--resume", "abc",
                    "--model-x", "y", "fix the --dangerously-skip-permissions bug"]
        #expect(AgentLaunchFlags.kept(agent: .claude, argv: argv) == ["--model", "opus", "--permission-mode", "acceptEdits"])
        #expect(AgentLaunchFlags.kept(agent: .claude, argv: ["claude", "--dangerously-skip-permissions"])
            == ["--dangerously-skip-permissions"])
        // A value it couldn't type plainly is dropped with its flag.
        #expect(AgentLaunchFlags.kept(agent: .claude, argv: ["claude", "--model", "$(boom)"]).isEmpty)
        // After "--" it's all prompt.
        #expect(AgentLaunchFlags.kept(agent: .claude, argv: ["claude", "--", "--model", "opus"]).isEmpty)
    }

    @Test func aResumedCodexKeepsItsFlagsBehindNode() {
        let argv = ["node", "/usr/local/bin/codex", "-c", "disable_paste_burst=true", "-m", "gpt-6", "-a", "never",
                    "--dangerously-bypass-approvals-and-sandbox", "--search", "do it"]
        #expect(AgentProcess.programIndex(.codex, in: argv) == 1)
        #expect(AgentProcess.programIndex(.claude, in: argv) == nil)
        let kept = AgentLaunchFlags.kept(agent: .codex, argv: Array(argv[1...]))
        #expect(kept == ["-m", "gpt-6", "-a", "never", "--dangerously-bypass-approvals-and-sandbox", "--search"])
        let id = "019a2b3c-0000-4000-8000-000000000001"
        #expect(AgentLaunchFlags.resumeLine(agent: .codex, id: id, flags: kept)
            == "codex -c disable_paste_burst=true -c check_for_update_on_startup=false resume \(id) " + kept.joined(separator: " "))
    }

    @MainActor @Test func continueTypesTheFlagsTheConversationStartedWith() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID().uuidString.lowercased()
        let store = ResumeFlags(url: url)
        let conversation = PaneConversation(agent: "claude", id: id)
        // Nothing known: Core's own line.
        #expect(store.resumeCommand(conversation) == conversation.resumeCommand)
        store.remember(id, flags: ["--model", "opus"])
        #expect(ResumeFlags(url: url).resumeCommand(conversation) == "claude --resume \(id) --model opus")
        // A model switched to later wins over the one it started on.
        store.remember(id, flags: ["--model", "opus", "--permission-mode", "auto"])
        let switched = PaneConversation(agent: "claude", id: id, model: "claude-fable-5-2")
        #expect(store.resumeCommand(switched) == "claude --resume \(id) --permission-mode auto --model 'claude-fable-5-2'")
        #expect(store.resumeCommand(PaneConversation(agent: "claude", id: "not-a-uuid")) == nil)
        for _ in 0..<ResumeFlags.limit { store.remember(UUID().uuidString, flags: []) }
        #expect(store.entries.count == ResumeFlags.limit && !store.entries.contains { $0.id == id })
    }

    @Test func aProcessesArgumentsAreReadExactly() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let pid = process.processIdentifier
        #expect(AgentProcess.arguments(of: pid) == ["/bin/sleep", "30"])
        #expect(AgentProcess.children(of: getpid()).contains(pid))
    }
}

struct OrcaKeepTerminalsTests {
    @Test func keptTerminalsComeBackOnlyWhileTheirSessionsRun() {
        let handoff = RestartHandoff(
            pid: 77, at: Date(timeIntervalSince1970: 0), claude: [:], stayAwakeOn: false, stayAwakeUntil: nil,
            hookAgents: [], keepWindows: nil)
        let kept = RemoteSession(id: "$1", name: "app", surface: UUID().uuidString, owner: 77)
        let other = RemoteSession(id: "$2", name: "web", surface: UUID().uuidString, owner: 88)
        // Days later is fine, unlike a restart's two minutes.
        #expect(KeepTerminalsQuit.isLive(handoff, sessions: [kept, other], isAlive: { $0 == 88 }))
        // The Mac restarted: no sessions, so Continue applies instead.
        #expect(!KeepTerminalsQuit.isLive(handoff, sessions: [other], isAlive: { $0 == 88 }))
        // That Lostty is still running.
        #expect(!KeepTerminalsQuit.isLive(handoff, sessions: [kept], isAlive: { _ in true }))
    }

    @MainActor @Test func aKeptQuitWhoseSessionsEndedIsDropped() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString).json")
        try RestartHandoff(
            pid: 77, at: Date(), claude: [:], stayAwakeOn: false, stayAwakeUntil: nil, hookAgents: [], keepWindows: nil
        ).save(to: url)
        let resumed = LosttyRestart.resumeIfRestarted(from: url, environment: [:]) { handoff in
            KeepTerminalsQuit.isLive(handoff, sessions: [], isAlive: { _ in false })
        }
        #expect(!resumed)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func theSettingIsOffUntilTurnedOnAndRemembered() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!OrcaSettings.load(from: url).keepTerminalsOnQuit)
        OrcaSettings(keepTerminalsOnQuit: true).save(to: url)
        #expect(OrcaSettings.load(from: url).keepTerminalsOnQuit)
    }
}

struct OrcaDiscardTests {
    let root: URL
    var repo: String { root.appendingPathComponent("app").path }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-discard-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main", repo], in: root.path)
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "first"], in: repo)
    }

    @discardableResult
    private func git(_ args: [String], in dir: String) throws -> String {
        let result = try #require(ProcessRunner.run(Git.executable, ["-C", dir] + args, timeout: 20))
        #expect(result.status == 0, "git \(args.joined(separator: " ")): \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func discardRemovesALosttyWorktreeWithItsWorkAndBranch() throws {
        let path = try WorktreeMaker.make(branch: "race-2", in: repo).get()
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "lost"], in: path)
        try "draft".write(toFile: path + "/unsaved.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: path + "/sub", withIntermediateDirectories: true)
        let target = try #require(WorktreeDiscard.target(for: path + "/sub"))
        // git names folders by their real path (/private/var, not /var).
        #expect(target.worktree == path && target.branch == "race-2")
        #expect(target.main == (try git(["rev-parse", "--show-toplevel"], in: repo)))
        #expect(WorktreeDiscard.discard(target) == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(Git.run(["show-ref", "--verify", "--quiet", "refs/heads/race-2"], in: repo) == nil)
    }

    @Test func onlyWorktreesLosttyMadeCanBeDiscarded() throws {
        let byHand = root.appendingPathComponent("by-hand").path
        try git(["worktree", "add", "-q", "-b", "mine", byHand], in: repo)
        #expect(WorktreeDiscard.target(for: byHand) == nil)
        #expect(WorktreeDiscard.target(for: repo) == nil)
        #expect(WorktreeDiscard.target(for: root.path) == nil)
    }
}
#endif
