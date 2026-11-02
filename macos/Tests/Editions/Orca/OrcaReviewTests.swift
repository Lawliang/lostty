#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct OrcaReviewNotesTests {
    @Test func notesReadAsOrcasDiffNotesOneBlockEach() {
        var notes = OrcaReviewNotes()
        notes.add(path: "src/auth/login.ts", line: 42, text: "Don't swallow this error")
        notes.add(path: "src/auth/login.ts", line: 50, text: "Extract this into a helper.\nAlso add a \"test\".")
        #expect(notes.beginSend() == """
            File: src/auth/login.ts
            Line: 42
            User comment: "Don't swallow this error"

            File: src/auth/login.ts
            Line: 50
            User comment: "Extract this into a helper.\\nAlso add a \\"test\\"."
            """)
    }

    @Test func blankNotesAreNotKept() {
        var notes = OrcaReviewNotes()
        notes.add(path: "a.swift", line: 1, text: "  \n ")
        #expect(notes.notes.isEmpty)
        #expect(notes.beginSend() == nil)
    }

    @Test func notesStayUntilAnAgentTookThem() {
        var notes = OrcaReviewNotes()
        notes.add(path: "a.swift", line: 3, text: "rename this")
        #expect(notes.beginSend() != nil)
        #expect(notes.beginSend() == nil, "one send at a time")
        notes.endSend(delivered: false)
        #expect(notes.notes.count == 1)
        #expect(!notes.isSending)
        #expect(notes.beginSend() != nil, "a refused send can go again")
        notes.endSend(delivered: true)
        #expect(notes.notes.isEmpty)
    }

    @Test func aNoteAddedWhileASendIsOnItsWayStays() {
        var notes = OrcaReviewNotes()
        notes.add(path: "a.swift", line: 3, text: "first")
        _ = notes.beginSend()
        notes.add(path: "a.swift", line: 9, text: "second")
        notes.endSend(delivered: true)
        #expect(notes.notes.map(\.text) == ["second"])
    }

    @Test func aNoteOnItsWayCannotBeDeleted() {
        var notes = OrcaReviewNotes()
        notes.add(path: "a.swift", line: 3, text: "first")
        let id = notes.notes[0].id
        _ = notes.beginSend()
        notes.remove(id)
        #expect(notes.notes.count == 1)
        notes.endSend(delivered: false)
        notes.remove(id)
        #expect(notes.notes.isEmpty)
    }

    @Test func aSendInFlightIsNotSavedAsHeld() throws {
        var notes = OrcaReviewNotes()
        notes.add(path: "a.swift", line: 3, text: "first")
        _ = notes.beginSend()
        let decoded = try JSONDecoder().decode(OrcaReviewNotes.self, from: JSONEncoder().encode(notes))
        #expect(decoded.notes == notes.notes)
        #expect(!decoded.isSending)
    }
}

struct OrcaNotesDropTests {
    private let back = UUID(), front = UUID(), tickets = UUID()
    private let visible = CGRect(x: 0, y: 0, width: 2000, height: 1500)

    private var cards: [(id: UUID, frame: CGRect)] {
        [(back, CGRect(x: 0, y: 0, width: 600, height: 400)),
         (front, CGRect(x: 400, y: 200, width: 600, height: 400)),
         (tickets, CGRect(x: 1200, y: 0, width: 600, height: 400))]
    }

    private func target(_ point: CGPoint) -> OrcaNotesDrop {
        OrcaNotesDrop.target(at: point, cards: cards, terminals: [back, front], visible: visible)
    }

    @Test func theFrontCardUnderThePointTakesTheNotes() {
        #expect(target(CGPoint(x: 100, y: 100)) == .terminal(back))
        #expect(target(CGPoint(x: 500, y: 300)) == .terminal(front))
    }

    @Test func emptyCanvasStartsANewAgent() {
        #expect(target(CGPoint(x: 1000, y: 1000)) == .canvas)
    }

    @Test func otherCardsAndOffCanvasTakeNothing() {
        #expect(target(CGPoint(x: 1300, y: 100)) == .nowhere)
        #expect(target(CGPoint(x: 2500, y: 100)) == .nowhere)
    }
}

struct OrcaDiffTests {
    @Test func linesKeepTheirNumbersAndRemovedLinesPointAtTheirPlace() {
        let files = OrcaDiff.parse("""
            diff --git a/src/app.swift b/src/app.swift
            index 1111111..2222222 100644
            --- a/src/app.swift
            +++ b/src/app.swift
            @@ -10,4 +10,4 @@ struct App {
             let a = 1
            -let b = 2
            +let b = 3
             let c = 4
            """)
        #expect(files.count == 1)
        let lines = files[0].lines
        #expect(files[0].path == "src/app.swift")
        #expect(lines.map(\.kind) == [.hunk, .context, .removed, .added, .context])
        #expect(lines[1].at == 10 && lines[1].old == 10 && lines[1].new == 10)
        #expect(lines[2].at == 11 && lines[2].old == 11 && lines[2].new == nil)
        #expect(lines[3].at == 11 && lines[3].new == 11)
        #expect(lines[4].at == 12)
        #expect(files[0].added == 1 && files[0].removed == 1)
    }

    @Test func deletedRenamedAndBinaryFilesKeepTheRightPath() {
        let files = OrcaDiff.parse("""
            diff --git a/old.txt b/old.txt
            deleted file mode 100644
            --- a/old.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -gone
            diff --git a/from.swift b/to.swift
            similarity index 90%
            rename from from.swift
            rename to to.swift
            --- a/from.swift
            +++ b/to.swift
            @@ -1 +1 @@
            -x
            +y
            diff --git a/logo.png b/logo.png
            Binary files a/logo.png and b/logo.png differ
            """)
        #expect(files.map(\.path) == ["old.txt", "to.swift", "logo.png"])
        #expect(files[2].isBinary)
    }

    @Test func anUntrackedFileIsAllNewLines() {
        let file = OrcaDiff.untracked("notes.md", text: "one\ntwo\n")
        #expect(file.lines.map(\.kind) == [.hunk, .added, .added])
        #expect(file.lines.compactMap(\.at) == [1, 2])
        #expect(OrcaDiff.untracked("logo.png", text: nil).isBinary)
    }

    @Test func aRepoShowsItsBranchSinceItLeftMainPlusUncommittedAndUntracked() throws {
        let repo = try OrcaTempRepo()
        try repo.write("kept.txt", "one\ntwo\nthree\n")
        try repo.git("add", ".")
        try repo.git("commit", "-qm", "base")
        try repo.git("checkout", "-qb", "feature")
        try repo.write("kept.txt", "one\nTWO\nthree\n")
        try repo.git("commit", "-qam", "change two")
        try repo.git("checkout", "-q", "main")
        try repo.write("main-only.txt", "x\n")
        try repo.git("add", ".")
        try repo.git("commit", "-qm", "main moves on")
        try repo.git("checkout", "-q", "feature")
        try repo.write("kept.txt", "one\nTWO\nthree\nfour\n")
        try repo.write("new.txt", "hello\n")

        let diff = try OrcaDiff.read(repo.url.path).get()
        #expect(diff.base == "main")
        #expect(diff.files.map(\.path) == ["kept.txt", "new.txt"])
        let kept = diff.files[0].lines.filter { $0.kind == .added }.map(\.text)
        #expect(kept == ["TWO", "four"])
    }

    @Test func onTheBaseBranchOnlyUncommittedChangesShow() throws {
        let repo = try OrcaTempRepo()
        try repo.write("a.txt", "a\n")
        try repo.git("add", ".")
        try repo.git("commit", "-qm", "base")
        try repo.write("a.txt", "b\n")
        let diff = try OrcaDiff.read(repo.url.path).get()
        #expect(diff.base == nil)
        #expect(diff.files.map(\.path) == ["a.txt"])
    }

    @Test func aFolderOutsideGitSaysSo() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orca-nogit-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(OrcaDiff.read(folder.path) == .failure(.notARepo))
    }
}

/// A git repo in a temporary folder, on branch main.
private struct OrcaTempRepo {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("orca-diff-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "test@example.com")
        try git("config", "user.name", "Test")
        try git("config", "commit.gpgsign", "false")
    }

    func write(_ name: String, _ text: String) throws {
        try text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func git(_ args: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", url.path] + args
        process.environment = ["HOME": url.path, "GIT_CONFIG_NOSYSTEM": "1"]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    }
}
#endif
