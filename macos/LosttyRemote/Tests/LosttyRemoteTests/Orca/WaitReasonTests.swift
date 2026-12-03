import Foundation
import Testing
@testable import LosttyRemote

struct WaitReasonTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func session(
        _ id: String = "$1", claude: ClaudeActivity? = .waiting, action: String? = nil, wait: WaitReason? = nil,
        owner: Int32? = 4242, activity: TimeInterval = 0
    ) -> RemoteSession {
        RemoteSession(
            id: id, name: "lostty", surface: "PANE", owner: owner, claude: claude, action: action,
            title: "✳ Fix the login bug", path: "/Users/me/projectrepos/lostty", command: "2.1.296",
            activity: now.addingTimeInterval(activity), wait: wait)
    }

    @Test func theMacsReasonIsReadFromTheListing() {
        let line = "$1\tx\tPANE\t4242\t\twaiting\t1\tzsh\t/x\t\t\t\tquestion\tt\n"
        let parsed = TmuxRemote.parse(line).first
        #expect(parsed?.wait == .question)
        #expect(parsed?.waitReason == .question)
        #expect(parsed?.waitReason?.attention == .needsYou)
    }

    @Test func aReasonThisBuildDoesntKnowIsDone() {
        let line = "$1\tx\tPANE\t4242\t\twaiting\t1\tzsh\t/x\t\t\t\tstopped\tt\n"
        #expect(TmuxRemote.parse(line).first?.waitReason == .finished)
        #expect(TmuxRemote.parse(line).first?.waitReason?.attention == .done)
    }

    @Test func withoutTheMacsReasonAnActionMeansAPermissionPrompt() {
        #expect(session(action: "Run the tests").waitReason == .permission)
        #expect(session(action: nil).waitReason == .finished)
        #expect(session(action: "").waitReason == .finished)
    }

    @Test func theMacsReasonWinsOverTheAction() {
        #expect(session(action: "Which database?", wait: .question).waitReason == .question)
    }

    @Test func onlyAWaitingTerminalAMacShowsHasAReason() {
        #expect(session(claude: .working, action: "Editing Foo.swift").waitReason == nil)
        #expect(session(claude: nil).waitReason == nil)
        #expect(session(owner: nil).waitReason == nil)
    }

    @Test func permissionQuestionAndFailureNeedYouAFinishedTurnIsDone() {
        #expect(WaitReason.allCases.map(\.attention) == [.needsYou, .needsYou, .needsYou, .done])
    }

    @Test func needsYouListsAboveDoneAboveTheRest() {
        let done = session("$1", activity: 30)
        let working = session("$2", claude: .working, activity: 60)
        let asks = session("$3", action: "Run the tests", activity: 0)
        let ordered = SessionLabel.ordered([done, working, asks]).active.map(\.id)
        #expect(ordered == ["$3", "$1", "$2"])
    }

    @Test func onlyAPermissionPromptReadsAllow() {
        #expect(SessionLabel.row(for: session(action: "Run the tests"), now: now).action == "Allow? Run the tests")
        let question = SessionLabel.row(for: session(action: "Which database?", wait: .question), now: now)
        #expect(question.action == "Which database?")
    }

    @Test func aWaitingNoteKeepsTheReason() {
        var log = NoteLog()
        log.sync(sessions: [session("$1", wait: .question), session("$2", wait: .failed), session("$3", wait: .finished)], now: now)
        let byID = Dictionary(uniqueKeysWithValues: log.notes.map { ($0.sessionID ?? "", $0) })
        #expect(byID["$1"]?.waitReason == .question)
        #expect(byID["$1"]?.body == "Has a question")
        #expect(byID["$2"]?.body == "Failed")
        #expect(byID["$3"]?.body == NoteLog.waitingBody)
        #expect(byID["$3"]?.waitReason?.attention == .done)
    }

    @Test func aNoteFromAMacWithoutReasonsReadsItsBody() {
        var log = NoteLog()
        log.sync(sessions: [session("$1", action: "Run the tests"), session("$2")], now: now)
        let byID = Dictionary(uniqueKeysWithValues: log.notes.map { ($0.sessionID ?? "", $0) })
        #expect(byID["$1"]?.wait == nil)
        #expect(byID["$1"]?.waitReason == .permission)
        #expect(byID["$2"]?.waitReason == .finished)
    }

    @Test func aNewReasonMidWaitIsNewsAgain() {
        var log = NoteLog()
        log.sync(sessions: [session(wait: .finished)], now: now)
        log.apply(.readAll, now: now)
        log.sync(sessions: [session(wait: .failed)], now: now.addingTimeInterval(5))
        #expect(log.notes.count == 1)
        #expect(!log.notes[0].read)
        #expect(log.notes[0].body == "Failed")
        #expect(log.notes[0].waitReason == .failed)
    }

    @Test func notesRoundTripTheirReasonAndOlderFilesStillRead() throws {
        var log = NoteLog()
        log.sync(sessions: [session(wait: .question)], now: now)
        #expect(try NoteLog.decode(log.json()) == log)
        let older = #"{"notes":[{"id":"00000000-0000-4000-8000-000000000001","kind":"waiting","created":1,"updated":1,"#
            + #""read":false,"title":"t","body":"Allow? Run it","sessionID":"$1"}],"waiting":["$1"]}"#
        #expect(try NoteLog.decode(Data(older.utf8)).notes.first?.waitReason == .permission)
        let newer = older.replacingOccurrences(of: #""sessionID":"$1""#, with: #""sessionID":"$1","wait":"stopped""#)
        #expect(try NoteLog.decode(Data(newer.utf8)).notes.first?.waitReason == .finished)
    }
}
