#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct OrcaLaunchTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("orca-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func addSetup(executable: Bool) throws {
        let script = folder.appendingPathComponent(RepoSetup.script)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: script.path)
    }

    @Test func aRepoWithASetupRunsItBeforeTheAgent() throws {
        #expect(RepoSetup.firstLine(in: folder.path, command: "claude") == "claude")
        #expect(RepoSetup.firstLine(in: folder.path, command: nil) == nil)
        try addSetup(executable: true)
        #expect(RepoSetup.firstLine(in: folder.path, command: "claude --model opus") == "./.lostty/setup && claude --model opus")
        #expect(RepoSetup.firstLine(in: folder.path, command: nil) == "./.lostty/setup")
    }

    @Test func aSetupThatIsntExecutableIsLeftAlone() throws {
        try addSetup(executable: false)
        #expect(RepoSetup.firstLine(in: folder.path, command: "codex") == "codex")
    }

    @MainActor @Test func aTerminalARequestOpenedCantOpenMore() throws {
        let url = folder.appendingPathComponent("spawned.json")
        let cap = SpawnCap(url: url)
        let parent = UUID().uuidString
        let child = UUID()
        #expect(cap.refusal(from: parent) == nil)
        #expect(cap.refusal(from: nil) == nil)
        cap.record(child: child, parent: parent, open: [parent, child.uuidString])
        #expect(cap.refusal(from: child.uuidString) == SpawnCap.message)
        // The one that asked can ask again (a race opens several).
        #expect(cap.refusal(from: parent) == nil)
        // Remembered by the next Lostty.
        #expect(SpawnCap(url: url).refusal(from: child.uuidString) == SpawnCap.message)
        // A phone's request (no pane asked) records nothing.
        let phones = UUID()
        cap.record(child: phones, parent: nil, open: [phones.uuidString])
        #expect(cap.refusal(from: phones.uuidString) == nil)
        // A pane that's gone is forgotten at the next record.
        cap.record(child: UUID(), parent: parent, open: [parent])
        #expect(cap.refusal(from: child.uuidString) == nil)
    }

    @Test func aCardTheOwnerOpenedIsRoyalAndOneATerminalOpenedIsPeasant() {
        let mine = UUID()
        let spawned = UUID()
        let parents = [spawned.uuidString: mine.uuidString]
        #expect(OrcaTier.of([mine], parents: parents) == .royal)
        #expect(OrcaTier.of([spawned], parents: parents) == .peasant)
        // Split by its owner, it's still the terminal another one opened.
        #expect(OrcaTier.of([spawned, UUID()], parents: parents) == .peasant)
        #expect(OrcaTier.of([UUID()], parents: [:]) == .royal)
    }
}
#endif
