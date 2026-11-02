#if os(macOS)
import Foundation
import Testing
@testable import LosttyRemote

/// Runs the reply and answer scripts in /bin/sh against a stand-in tmux
/// that reads the terminal's state from files and logs what it's told.
struct QuickReplyTests {
    let root: URL
    var tmux: String { TmuxRemote.shellQuote(root.appendingPathComponent("tmux").path) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("quick-reply-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fake = """
            #!/bin/sh
            d=$(dirname "$0")
            case $1 in
            display-message)
              n=$(cat "$d/count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$d/count"
              if [ -f "$d/state$n" ]; then cat "$d/state$n"; else cat "$d/state1"; fi;;
            set-buffer) printf '%s' "$5" > "$d/buffer";;
            paste-buffer) printf 'paste %s|' "$(cat "$d/buffer")" >> "$d/log";;
            send-keys) printf 'keys %s|' "$4" >> "$d/log";;
            capture-pane) cat "$d/pane";;
            esac
            """
        let url = root.appendingPathComponent("tmux")
        try fake.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// The terminal as display-message reads it: first at the check before
    /// the paste, then at the one before Enter.
    private func state(_ states: String...) throws {
        for (i, s) in states.enumerated() {
            try s.write(to: root.appendingPathComponent("state\(i + 1)"), atomically: true, encoding: .utf8)
        }
    }

    private func run(_ script: String) throws -> (status: Int32, log: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try process.run()
        process.waitUntilExit()
        let log = (try? String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8)) ?? ""
        return (process.terminationStatus, log)
    }

    private func reply(_ text: String, name: String = "lostty") throws -> (status: Int32, log: String) {
        try run(QuickReply.script(tmux: tmux, sessionID: "$1", name: name, text: text))
    }

    private func refusal(_ status: Int32) -> QuickReply.Refusal? { QuickReply.Exit.refusal(exitCode: Int(status)) }

    @Test func aDoneTerminalGetsThePasteThenEnter() throws {
        try state("lostty\twaiting\tfinished\t")
        let result = try reply("run the tests")
        #expect(result.status == 0)
        #expect(result.log == "paste run the tests|keys Enter|")
    }

    @Test func aTextWithQuotesAndNewlinesArrivesWhole() throws {
        try state("lostty\twaiting\t\t")
        let result = try reply("it's \"fine\"\nsecond line; $HOME")
        #expect(result.status == 0)
        #expect(result.log == "paste it's \"fine\"\nsecond line; $HOME|keys Enter|")
    }

    @Test func aPermissionPromptIsRefusedAndNothingIsTyped() throws {
        try state("lostty\twaiting\tpermission\tRun the tests")
        let result = try reply("yes")
        #expect(refusal(result.status) == .asksPermission)
        #expect(result.log.isEmpty)
    }

    @Test func withoutTheMacsReasonAKeptActionIsAPermissionPrompt() throws {
        try state("lostty\twaiting\t\tRun the tests")
        #expect(refusal(try reply("yes").status) == .asksPermission)
    }

    @Test func aQuestionMenuIsRefused() throws {
        try state("lostty\twaiting\tquestion\t")
        let result = try reply("postgres")
        #expect(refusal(result.status) == .asksQuestion)
        #expect(result.log.isEmpty)
    }

    @Test func aTerminalWithoutClaudeNeverGetsTheTextAsACommand() throws {
        try state("lostty\t\t\t")
        let result = try reply("rm -rf build")
        #expect(refusal(result.status) == .noClaude)
        #expect(result.log.isEmpty)
    }

    @Test func aSessionThatChangedNameIsLeftAlone() throws {
        try state("other\twaiting\tfinished\t")
        let result = try reply("continue")
        #expect(refusal(result.status) == .ended)
        #expect(result.log.isEmpty)
    }

    @Test func aWorkingClaudeTakesTheReply() throws {
        try state("lostty\tworking\t\tEditing Foo.swift")
        #expect(try reply("also fix the tests").log == "paste also fix the tests|keys Enter|")
    }

    @Test func aPromptThatAppearsAfterThePasteHoldsBackEnter() throws {
        try state("lostty\twaiting\tfinished\t", "lostty\twaiting\tpermission\tRun it")
        let result = try reply("continue")
        #expect(refusal(result.status) == .pastedNotSent)
        #expect(result.log == "paste continue|")
    }

    @Test func theRowRefusesWhatTheMacWouldRefuse() {
        func session(_ claude: ClaudeActivity?, action: String? = nil, wait: WaitReason? = nil) -> RemoteSession {
            RemoteSession(id: "$1", name: "x", surface: "P", owner: 1, claude: claude, action: action, wait: wait)
        }
        #expect(QuickReply.refusal(for: session(.waiting)) == nil)
        #expect(QuickReply.refusal(for: session(.waiting, action: "Run it")) == .asksPermission)
        #expect(QuickReply.refusal(for: session(.waiting, wait: .question)) == .asksQuestion)
        #expect(QuickReply.refusal(for: session(.waiting, wait: .failed)) == nil)
        #expect(QuickReply.refusal(for: session(nil)) == .noClaude)
    }

    @Test func controlCharactersCantEndThePasteEarly() {
        #expect(QuickReply.clean("ok\u{1B}[201~rm -rf /\r") == "ok[201~rm -rf /")
        #expect(QuickReply.clean("  \n line one\n\tline two \n") == "line one\n\tline two")
        #expect(QuickReply.clean(" \n ") == nil)
    }

    // MARK: Permission menu

    static let bashPrompt = """
        ╭──────────────────────────────────────────╮
        │ Bash command                             │
        │                                          │
        │   swift test                             │
        │   Run the package tests                  │
        │                                          │
        │ Do you want to proceed?                  │
        │ ❯ 1. Yes                                 │
        │   2. Yes, and don't ask again for swift  │
        │   3. No, and tell Claude what to do      │
        │      differently (esc)                   │
        ╰──────────────────────────────────────────╯
        """

    @Test func readsClaudeCodesPermissionMenu() {
        #expect(PermissionMenu.parse(screen: Self.bashPrompt) == PermissionMenu(question: "Do you want to proceed?"))
        let plain = "Do you want to make this edit to Foo.swift?\n❯ 1. Yes\n  2. Yes, allow all edits\n  3. No\n"
        #expect(PermissionMenu.parse(screen: plain)?.question == "Do you want to make this edit to Foo.swift?")
    }

    @Test func noMenuMeansNoButtons() {
        #expect(PermissionMenu.parse(screen: "> run the tests\n\n✳ Done.\n") == nil)
        // A list in Claude's answer isn't a menu without a No.
        #expect(PermissionMenu.parse(screen: "1. Yes, it builds\n2. The tests pass\n") == nil)
        // A question menu isn't a permission menu.
        #expect(PermissionMenu.parse(screen: "Which database?\n❯ 1. Postgres\n  2. SQLite\n") == nil)
    }

    @Test func yesIsOneAndNoIsEscape() throws {
        try Self.bashPrompt.write(to: root.appendingPathComponent("pane"), atomically: true, encoding: .utf8)
        try state("lostty")
        #expect(try run(PermissionMenu.answerScript(tmux: tmux, answer: .yes, sessionID: "$1", name: "lostty")).log
            == "keys 1|")
        #expect(try run(PermissionMenu.answerScript(tmux: tmux, answer: .no, sessionID: "$1", name: "lostty")).log
            == "keys 1|keys Escape|")
    }

    @Test func aMenuThatWentAwaySendsNothing() throws {
        try "> \n✳ Working…\n".write(to: root.appendingPathComponent("pane"), atomically: true, encoding: .utf8)
        try state("lostty")
        let result = try run(PermissionMenu.answerScript(tmux: tmux, answer: .yes, sessionID: "$1", name: "lostty"))
        #expect(result.status == 3)
        #expect(result.log.isEmpty)
    }
}
#endif
