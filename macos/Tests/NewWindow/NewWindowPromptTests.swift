#if os(macOS)
import AppKit
import LosttyRemote
import Testing
@testable import Lostty

@MainActor
struct NewWindowPromptTests {
    let repo = NewWindowRepo(root: "/r/app", checkout: "/r/app", commonDir: "/r/app/.git", branch: "main")

    private func makeWindow() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
                 backing: .buffered, defer: false)
    }

    private func key(_ characters: String, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: 0)!
    }

    @Test func aFocusedCardsQuestionTakesItsKeys() {
        let window = makeWindow()
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "card", takesKeys: { true }) { _, _ in }
        #expect(prompt.take(key("3", in: window)))
        #expect(prompt.stage == .projects)
    }

    @Test func returnMakesANewWorktree() {
        let window = makeWindow()
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "window") { _, _ in }
        #expect(prompt.take(key("\r", in: window)))
        #expect(prompt.stage == .working)
    }

    @Test func threeListsProjectsAndEscGoesBack() {
        let window = makeWindow()
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "window") { _, _ in }
        #expect(prompt.take(key("3", in: window)))
        #expect(prompt.stage == .projects)
        #expect(prompt.shown.last?.isHome == true)
        prompt.query = "zzz-none"
        #expect(prompt.shown.isEmpty)
        #expect(prompt.take(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!))
        #expect(prompt.stage == .choosing)
    }

    @Test func aProjectZonesCardMakesItsWorktreeWithoutAsking() {
        let prompt = NewWindowPrompt(repo: repo, worktreeAtOnce: true, window: makeWindow()) { _, _ in }
        #expect(prompt.stage == .working)
    }

    @Test func withNoRepoItStartsOnTheProjectsAndEscKeepsTheTerminal() {
        let window = makeWindow()
        var picked: String??
        let prompt = NewWindowPrompt(repo: nil, projectsIn: "/nowhere", window: window) { folder, _ in picked = folder }
        #expect(prompt.stage == .projects)
        #expect(prompt.shown.map(\.isHome) == [true])
        prompt.back()
        #expect(prompt.stage == .agent)
        prompt.pickAgent(nil)
        #expect(picked == .some(nil))
    }

    @Test func aTerminalOutsideAnyRepoLooksBesideTheZonesFolders() {
        #expect(NewWindowProject.folder(near: ["/nowhere/x", NSTemporaryDirectory()])
            == (NSTemporaryDirectory() as NSString).deletingLastPathComponent)
    }

    private func withFolder(_ test: (String) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NewWindowProjects-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try test(dir)
    }

    @Test func projectsAreTheFoldersBesideTheTerminalsMostRecentFirst() throws {
        try withFolder { dir in
            let files = FileManager.default
            for (name, age) in [("old", 100.0), ("new", 10.0), ("here", 0.0)] {
                try files.createDirectory(atPath: "\(dir)/\(name)/.git", withIntermediateDirectories: true)
                try files.setAttributes(
                    [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: "\(dir)/\(name)/.git")
            }
            // Not a repo, just made in Finder; a file and a hidden folder aren't projects.
            try files.createDirectory(atPath: "\(dir)/friendgroup", withIntermediateDirectories: true)
            try files.createDirectory(atPath: "\(dir)/.hidden", withIntermediateDirectories: true)
            #expect(files.createFile(atPath: "\(dir)/notes.txt", contents: nil))
            let names = NewWindowProject.list(near: "\(dir)/here").map(\.name)
            #expect(names == ["friendgroup", "new", "old", "Home folder"])
        }
    }

    @Test func aSearchThatFindsNothingNamesANewFolderAndStartsThere() throws {
        try withFolder { dir in
            var picked: String??
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: makeWindow()) { folder, _ in picked = folder }
            prompt.query = "brand-new "
            prompt.chooseSelected()
            #expect(prompt.stage == .naming)
            #expect(prompt.folderName == "brand-new")
            prompt.makeFolder()
            prompt.pickAgent(nil)
            #expect(picked == .some("\(dir)/brand-new"))
            #expect(NewWindowProject.list(in: dir, leaving: nil).map(\.name) == ["brand-new", "Home folder"])
        }
    }

    @Test func aNewFoldersNameMustBeFreeAndPlain() throws {
        try withFolder { dir in
            try FileManager.default.createDirectory(atPath: "\(dir)/taken", withIntermediateDirectories: true)
            var ended = false
            let window = makeWindow()
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: window) { _, _ in ended = true }
            prompt.nameFolder()
            for name in ["", "  ", "taken", "..", ".hidden", "a/b"] {
                prompt.folderName = name
                prompt.makeFolder()
                #expect(prompt.error != nil, "\(name)")
            }
            #expect(!ended)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir) == ["taken"])
            prompt.back()
            #expect(prompt.stage == .projects)
            #expect(prompt.error == nil)
        }
    }

    private final class Asked: @unchecked Sendable { var folders: [String] = [] }

    @Test func aNewFolderGetsNoRepoUnlessAsked() throws {
        try withFolder { dir in
            let asked = Asked()
            var picked: String??
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: makeWindow(), makeRepo: {
                asked.folders.append($0)
                return nil
            }, finish: { folder, _ in picked = folder })
            prompt.nameFolder()
            prompt.folderName = "plain"
            prompt.makeFolder()
            prompt.pickAgent(nil)
            #expect(picked == .some("\(dir)/plain"))
            #expect(asked.folders.isEmpty)
        }
    }

    @Test func aFailedGitHubRepoKeepsTheFolderAndCanBeTriedAgain() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NewWindowProjects-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let asked = Asked()
        var picked: String??
        let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: makeWindow(), makeRepo: {
            asked.folders.append($0)
            return asked.folders.count == 1 ? .init(message: "offline") : nil
        }, finish: { folder, _ in picked = folder })
        prompt.nameFolder()
        prompt.folderName = "app"
        prompt.wantsGitHub = true
        prompt.makeFolder()
        #expect(prompt.stage == .creating)
        while prompt.stage == .creating { await Task.yield() }
        #expect(prompt.error == "offline")
        #expect(prompt.madeFolder?.path == "\(dir)/app")
        #expect(picked == nil)
        prompt.makeFolder()
        while prompt.stage != .agent { await Task.yield() }
        prompt.pickAgent(nil)
        #expect(picked == .some("\(dir)/app"))
        #expect(asked.folders == ["\(dir)/app", "\(dir)/app"])
    }

    /// A gh that does what `gh repo create` does with its arguments, to a
    /// bare repo beside the folder, and writes them down.
    private func fakeGH(in dir: String, fails: Bool = false) throws -> String {
        let path = "\(dir)/gh"
        let body = fails ? "echo 'GraphQL: Name already exists on this account' >&2; exit 1" : """
        printf '%s\\n' "$@" > '\(dir)/args'
        git init --quiet --bare '\(dir)/remote.git' && git -C "$5" remote add origin '\(dir)/remote.git' \
          && git -C "$5" push --quiet -u origin HEAD
        """
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    @Test func aRepoIsPrivateHasAFirstCommitAndIsPushed() throws {
        try withFolder { dir in
            let folder = "\(dir)/my app"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            #expect(NewProjectRepo.make(in: folder, gh: try fakeGH(in: dir)) == nil)
            let args = try String(contentsOfFile: "\(dir)/args", encoding: .utf8).split(separator: "\n").map(String.init)
            #expect(args == ["repo", "create", "--private", "--source", folder, "--remote", "origin", "--push", "--", "my app"])
            #expect(NewWindowRepo.read(pwd: folder)?.branch == "main")
            #expect(Git.run(["rev-parse", "main"], in: "\(dir)/remote.git") == Git.run(["rev-parse", "HEAD"], in: folder))
        }
    }

    @Test func aGitHubFailureLeavesGitSetUpAndTryingAgainFinishes() throws {
        try withFolder { dir in
            let folder = "\(dir)/app"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            #expect(NewProjectRepo.make(in: folder, gh: try fakeGH(in: dir, fails: true))?.message
                .contains("Name already exists") == true)
            #expect(NewProjectRepo.make(in: folder, gh: nil)?.message.contains("gh") == true)
            #expect(NewProjectRepo.make(in: folder, gh: try fakeGH(in: dir)) == nil)
            #expect(Git.run(["rev-list", "--count", "HEAD"], in: folder) == "1\n")
        }
    }

    @Test func downPastTheLastFolderIsTheNewFolderRow() throws {
        try withFolder { dir in
            let window = makeWindow()
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: window) { _, _ in }
            for _ in 0..<3 {
                #expect(prompt.take(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: 125)!))
            }
            #expect(prompt.selected == prompt.shown.count)
            prompt.chooseSelected()
            #expect(prompt.stage == .naming)
        }
    }

    @Test func anotherCardsQuestionLeavesTheKeysToTheFocusedCard() {
        let window = makeWindow()
        var picked: String??
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "card", takesKeys: { false }) { folder, _ in picked = folder }
        #expect(!prompt.take(key("3", in: window)))
        #expect(picked == nil)
    }

    @Test func aNewTerminalAsksWhichAgentAndANumberStartsIt() {
        let window = makeWindow()
        var started: (folder: String?, agent: TerminalAgent?)?
        let prompt = NewWindowPrompt(repo: repo, window: window) { started = ($0, $1) }
        #expect(prompt.take(key("1", in: window)))
        #expect(prompt.stage == .agent)
        #expect(started == nil)
        #expect(prompt.take(key("2", in: window)))
        #expect(started?.folder == nil)
        #expect(started?.agent == NewWindowPrompt.agents[1])
    }

    @Test func aTerminalWithNoProjectAsksOnlyTheAgentAndEscIsAShell() {
        let window = makeWindow()
        var started: (folder: String?, agent: TerminalAgent?)?
        let prompt = NewWindowPrompt(repo: nil, window: window) { started = ($0, $1) }
        #expect(prompt.stage == .agent)
        #expect(prompt.take(key("9", in: window)))
        #expect(started == nil)
        #expect(prompt.take(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!))
        #expect(started != nil)
        #expect(started?.agent == nil)
    }

    @Test func theAgentsAreClaudeFirstThenTheOthers() {
        #expect(NewWindowPrompt.agents.first == .claude)
        #expect(NewWindowPrompt.agents.contains(.codex))
    }
}
#endif
