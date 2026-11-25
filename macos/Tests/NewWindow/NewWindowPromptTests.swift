#if os(macOS)
import AppKit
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
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "card", takesKeys: { true }) { _ in }
        #expect(prompt.take(key("3", in: window)))
        #expect(prompt.stage == .projects)
    }

    @Test func returnMakesANewWorktree() {
        let window = makeWindow()
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "window") { _ in }
        #expect(prompt.take(key("\r", in: window)))
        #expect(prompt.stage == .working)
    }

    @Test func threeListsProjectsAndEscGoesBack() {
        let window = makeWindow()
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "window") { _ in }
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
        let prompt = NewWindowPrompt(repo: repo, worktreeAtOnce: true, window: makeWindow()) { _ in }
        #expect(prompt.stage == .working)
    }

    @Test func withNoRepoItStartsOnTheProjectsAndEscKeepsTheTerminal() {
        let window = makeWindow()
        var picked: String??
        let prompt = NewWindowPrompt(repo: nil, projectsIn: "/nowhere", window: window) { picked = $0 }
        #expect(prompt.stage == .projects)
        #expect(prompt.shown.map(\.isHome) == [true])
        prompt.back()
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
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: makeWindow()) { picked = $0 }
            prompt.query = "brand-new "
            prompt.chooseSelected()
            #expect(prompt.stage == .naming)
            #expect(prompt.folderName == "brand-new")
            prompt.makeFolder()
            #expect(picked == .some("\(dir)/brand-new"))
            #expect(NewWindowProject.list(in: dir, leaving: nil).map(\.name) == ["brand-new", "Home folder"])
        }
    }

    @Test func aNewFoldersNameMustBeFreeAndPlain() throws {
        try withFolder { dir in
            try FileManager.default.createDirectory(atPath: "\(dir)/taken", withIntermediateDirectories: true)
            var ended = false
            let window = makeWindow()
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: window) { _ in ended = true }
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

    @Test func downPastTheLastFolderIsTheNewFolderRow() throws {
        try withFolder { dir in
            let window = makeWindow()
            let prompt = NewWindowPrompt(repo: nil, projectsIn: dir, window: window) { _ in }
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
        let prompt = NewWindowPrompt(repo: repo, window: window, noun: "card", takesKeys: { false }) { picked = $0 }
        #expect(!prompt.take(key("3", in: window)))
        #expect(picked == nil)
    }
}
#endif
