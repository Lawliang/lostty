#if os(macOS)
import Foundation
import LosttyRemote
import Testing
@testable import Lostty

@MainActor
struct OrcaPushKeeperTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("orca-push-\(UUID().uuidString)")

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func waitingNotes() -> NoteLog {
        var log = NoteLog()
        log.sync(sessions: [RemoteSession(
            id: "$1", name: "lostty", surface: "PANE", owner: 1, claude: .waiting, action: "Run the tests",
            title: "✳ Fix it", path: "/tmp", command: "2.1.296")], now: Date())
        return log
    }

    let pushPhone = ["P1": PhoneNoteSettings(phoneID: "P1", name: "iPhone", settings: NoteSettings(waiting: .push))]

    func settle(_ keeper: OrcaPushKeeper) async {
        for _ in 0..<50 where keeper.recent.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func withoutAnAppleKeyItHoldsThePushAndSaysWhatsMissing() async throws {
        try write("push.json", #"{"macIdleMinutes": 0}"#)
        try write("push/phones/P1.json", #"{"phoneID":"P1","name":"iPhone","token":"abc","sandbox":true}"#)
        let keeper = OrcaPushKeeper(root: root) { [] }
        keeper.notesChanged(waitingNotes(), phones: pushPhone)
        #expect(keeper.missing == [.authKey, .teamID, .pushAppID])
        let status = try String(contentsOf: root.appendingPathComponent("push/status.json"), encoding: .utf8)
        #expect(PushStatus.parse(status)?.missing == [
            "An APNs auth key (.p8) and its Key ID", "Your Apple Team ID",
            "An App ID for the phone app with Push Notifications on",
        ])
        await settle(keeper)
        #expect(keeper.recent.map(\.text) == ["Held, push isn't set up · Needs You: Fix it · Allow? Run the tests"])
        // The same notes again: nothing new to send.
        keeper.review()
        try await Task.sleep(for: .milliseconds(300))
        #expect(keeper.recent.count == 1)
    }

    @Test func aTerminalOpenOnThePhoneIsntPushed() async throws {
        try write("push.json", #"{"macIdleMinutes": 0}"#)
        try write("push/phones/P1.json", #"{"phoneID":"P1","name":"iPhone","token":"abc","sandbox":true}"#)
        let keeper = OrcaPushKeeper(root: root) { ["$1"] }
        keeper.notesChanged(waitingNotes(), phones: pushPhone)
        try await Task.sleep(for: .milliseconds(500))
        #expect(keeper.recent.isEmpty)
    }

    @Test func withoutAPhoneTokenNothingIsReviewed() async throws {
        let keeper = OrcaPushKeeper(root: root) { [] }
        keeper.notesChanged(waitingNotes(), phones: pushPhone)
        #expect(keeper.missing.contains(.phoneToken))
        try await Task.sleep(for: .milliseconds(300))
        #expect(keeper.recent.isEmpty)
    }

    @Test func theRulesAreSavedWhereTheEditionKeepsItsData() throws {
        let keeper = OrcaPushKeeper(root: root) { [] }
        keeper.settings.macIdleMinutes = 5
        keeper.settings.onlyNeedsYou = true
        let saved = try JSONDecoder().decode(PushSettings.self, from: Data(contentsOf: root.appendingPathComponent("push.json")))
        #expect(saved == PushSettings(macIdleMinutes: 5, onlyNeedsYou: true, cooldownSeconds: 60))
        #expect(OrcaPushKeeper.standardRoot.path.hasSuffix("Application Support/Lostty/editions/orca"))
    }
}
#endif
