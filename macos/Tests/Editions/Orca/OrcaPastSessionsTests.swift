#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct OrcaPastSessionsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("orca-sessions-\(UUID().uuidString)")
    private let folder = "/Users/me/code/my_app.web"
    private let old = UUID().uuidString, new = UUID().uuidString, empty = UUID().uuidString

    private func transcript(_ id: String, _ lines: [String], age: TimeInterval) throws {
        let dir = root.appendingPathComponent(OrcaPastSessions.projectFolder(folder))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(id).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
    }

    private func prompt(_ text: String) -> String {
        #"{"type":"user","message":{"role":"user","content":"\#(text)"}}"#
    }

    @Test func claudeNamesAProjectFolderWithDashes() {
        #expect(OrcaPastSessions.projectFolder("/Users/me/code/my_app.web") == "-Users-me-code-my-app-web")
    }

    @Test func sessionsComeNewestFirstNamedByTheirFirstPrompt() throws {
        try transcript(old, [prompt("Fix the login bug"), prompt("and the test")], age: 7200)
        try transcript(new, [#"{"type":"user","isMeta":true,"message":{"content":"<command-name>/clear</command-name>"}}"#,
                               prompt("Add dark mode")], age: 60)
        try transcript(empty, [#"{"type":"summary","summary":"x"}"#], age: 10)
        let sessions = OrcaPastSessions.list(in: folder, roots: [root.path])
        #expect(sessions.map(\.id) == [new, old])
        #expect(sessions.map(\.firstPrompt) == ["Add dark mode", "Fix the login bug"])
    }

    @Test func theMenuListsOnlySoMany() throws {
        let ids = (0..<5).map { _ in UUID().uuidString }
        for (number, id) in ids.enumerated() { try transcript(id, [prompt("task \(number)")], age: TimeInterval(number * 10)) }
        try transcript("not-a-uuid", [prompt("newest")], age: 0)
        #expect(OrcaPastSessions.list(in: folder, roots: [root.path], limit: 3).map(\.id) == Array(ids.prefix(3)))
    }

    @Test func aFolderWithNoSessionsListsNone() {
        #expect(OrcaPastSessions.list(in: "/nowhere", roots: [root.path]).isEmpty)
    }

    @Test func aTitleIsOneShortLine() {
        let long = OrcaPastSession(id: "a", firstPrompt: String(repeating: "word ", count: 30) + "\nmore", modified: Date())
        let title = OrcaPastSessions.title(long)
        #expect(!title.contains("\n"))
        #expect(title.contains("… · "))
    }
}
#endif
