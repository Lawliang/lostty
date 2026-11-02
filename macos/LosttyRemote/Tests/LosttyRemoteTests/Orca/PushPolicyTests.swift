import Foundation
import Testing
@testable import LosttyRemote

struct PushPolicyTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let away = 10 * 60.0

    func session(_ id: String = "$1", action: String? = nil, wait: WaitReason? = nil) -> RemoteSession {
        RemoteSession(
            id: id, name: "lostty", surface: "PANE", owner: 4242, claude: .waiting, action: action,
            title: "✳ Fix the login bug", path: "/x", command: "2.1.296", wait: wait)
    }

    func log(_ sessions: [RemoteSession], at date: Date? = nil) -> NoteLog {
        var log = NoteLog()
        log.sync(sessions: sessions, now: date ?? now)
        return log
    }

    func moment(idle: TimeInterval? = 600, open: Set<String> = [], after seconds: TimeInterval = 0) -> PushMoment {
        PushMoment(now: now.addingTimeInterval(seconds), macIdle: idle, openOnPhone: open)
    }

    func alerts(_ out: [PushOut]) -> [PushAlert] {
        out.compactMap { if case .alert(let a) = $0 { a } else { nil } }
    }

    @Test func aWaitingTerminalPushesOnceWithItsKind() {
        var ledger = PushLedger()
        let notes = log([session("$1", action: "Run the tests"), session("$2")])
        let sent = alerts(ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment()))
        #expect(sent.map(\.sessionID) == ["$1", "$2"] || sent.map(\.sessionID) == ["$2", "$1"])
        #expect(Set(sent.map(\.attention)) == [.needsYou, .done])
        #expect(sent.first { $0.sessionID == "$1" }?.body == "Allow? Run the tests")
        let again = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(after: 120))
        #expect(again.isEmpty)
    }

    @Test func nothingPushesUnlessThePhoneChosePush() {
        var ledger = PushLedger()
        let waved = ledger.review(log([session()]), delivery: .wave, settings: PushSettings(), at: moment())
        #expect(waved.isEmpty)
    }

    @Test func onlyNeedsYouLeavesFinishedTurnsInTheInbox() {
        var ledger = PushLedger()
        let settings = PushSettings(onlyNeedsYou: true)
        let notes = log([session("$1", wait: .finished), session("$2", wait: .question), session("$3", wait: .failed)])
        let sent = alerts(ledger.review(notes, delivery: .push, settings: settings, at: moment()))
        #expect(Set(sent.compactMap(\.sessionID)) == ["$2", "$3"])
    }

    @Test func atTheMacNothingPushesUntilItHasBeenIdleLongEnough() {
        var ledger = PushLedger()
        let notes = log([session()])
        let busy = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(idle: 30))
        #expect(busy.isEmpty)
        let almost = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(idle: 119))
        #expect(almost.isEmpty)
        // You walked away: the note still waiting goes now.
        let left = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(idle: 120))
        #expect(alerts(left).count == 1)
    }

    @Test func theIdleRuleIsASetting() {
        var ledger = PushLedger()
        let always = PushSettings(macIdleMinutes: 0)
        let anyway = ledger.review(log([session()]), delivery: .push, settings: always, at: moment(idle: 1))
        #expect(alerts(anyway).count == 1)
        var other = PushLedger()
        let five = PushSettings(macIdleMinutes: 5)
        let notYet = other.review(log([session()]), delivery: .push, settings: five, at: moment(idle: 240))
        #expect(notYet.isEmpty)
    }

    @Test func unknownIdleNeverHoldsAPushBack() {
        var ledger = PushLedger()
        let unknown = ledger.review(log([session()]), delivery: .push, settings: PushSettings(), at: moment(idle: nil))
        #expect(alerts(unknown).count == 1)
    }

    @Test func aTerminalOpenOnThePhoneDoesntPush() {
        var ledger = PushLedger()
        let notes = log([session("$1"), session("$2")])
        let sent = alerts(ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(open: ["$1"])))
        #expect(sent.map(\.sessionID) == ["$2"])
    }

    @Test func aNewEpisodeInsideTheCooldownWaitsForIt() {
        var ledger = PushLedger()
        let settings = PushSettings(cooldownSeconds: 60)
        var notes = log([session()])
        _ = ledger.review(notes, delivery: .push, settings: settings, at: moment())
        // Answered, then waiting again 20 s later: a new episode.
        notes.sync(sessions: [], now: now.addingTimeInterval(10))
        notes.sync(sessions: [session()], now: now.addingTimeInterval(20))
        let cooling = ledger.review(notes, delivery: .push, settings: settings, at: moment(after: 20))
        #expect(cooling.isEmpty)
        let cooled = ledger.review(notes, delivery: .push, settings: settings, at: moment(after: 61))
        #expect(alerts(cooled).count == 1)
    }

    @Test func aDifferentKindIsntHeldByTheCooldown() {
        var ledger = PushLedger()
        var notes = log([session(wait: .finished)])
        _ = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment())
        notes.sync(sessions: [session(wait: .failed)], now: now.addingTimeInterval(5))
        let sent = alerts(ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(after: 5)))
        #expect(sent.map(\.attention) == [.needsYou])
        #expect(sent.first?.body == "Failed")
    }

    @Test func aNoteReadElsewhereTakesItsBannerAway() {
        var ledger = PushLedger()
        var notes = log([session("$1"), session("$2")])
        _ = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment())
        let first = notes.notes.first { $0.sessionID == "$1" }!.id
        notes.apply(.read([first]), now: now)
        let read = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(after: 1))
        #expect(read == [.dismiss(first)])
        // Only once, and never for a note that was never pushed.
        let readAgain = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(after: 2))
        #expect(readAgain.isEmpty)
        var quiet = PushLedger()
        let neverSent = quiet.review(notes, delivery: .push, settings: PushSettings(), at: moment(idle: 1))
        #expect(neverSent.isEmpty)
    }

    @Test func aNoteDeletedElsewhereTakesItsBannerAwayToo() {
        var ledger = PushLedger()
        var notes = log([session()])
        _ = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment())
        let id = notes.notes[0].id
        notes.apply(.delete([id]), now: now)
        let deleted = ledger.review(notes, delivery: .push, settings: PushSettings(), at: moment(after: 1))
        #expect(deleted == [.dismiss(id)])
    }

    @Test func titleAndBodyAreSquashedAndClipped() {
        #expect(PushAlert.clip("  Allow?\n  Run   the tests ", to: 180) == "Allow? Run the tests")
        let long = String(repeating: "word ", count: 60)
        let clipped = PushAlert.clip(long, to: 180)
        #expect(clipped.count <= 180)
        #expect(clipped.hasSuffix("\u{2026}"))
        var ledger = PushLedger()
        let sent = alerts(ledger.review(log([session(action: long)]), delivery: .push, settings: PushSettings(), at: moment()))
        #expect(sent.first?.body.count ?? 0 <= PushAlert.bodyLimit)
    }

    @Test func settingsFromAFileFillWhatsMissing() throws {
        let read = try JSONDecoder().decode(PushSettings.self, from: Data(#"{"macIdleMinutes": 0}"#.utf8))
        #expect(read == PushSettings(macIdleMinutes: 0, onlyNeedsYou: false, cooldownSeconds: 60))
        let negative = try JSONDecoder().decode(PushSettings.self, from: Data(#"{"macIdleMinutes": -3}"#.utf8))
        #expect(negative.macIdleMinutes == 0)
    }

    @Test func aTappedPushOpensItsTerminal() throws {
        let alert = PushAlert(noteID: UUID(), sessionID: "$7", attention: .needsYou, title: "t", body: "b")
        let payload = PushPayload.json(.alert(alert), badge: 3)
        // Through JSON, as APNs delivers it.
        let delivered = try #require(
            JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: payload)) as? [AnyHashable: Any])
        #expect(PushPayload.sessionID(in: delivered) == "$7")
        #expect((delivered["aps"] as? [String: Any])?["badge"] as? Int == 3)
        #expect(PushPayload.sessionID(in: ["lostty": ["session": "rm -rf"]]) == nil)
        #expect(PushPayload.sessionID(in: [:]) == nil)
        let id = UUID()
        #expect(PushPayload.dismissed(in: PushPayload.json(.dismiss(id), badge: nil)) == id.uuidString)
    }

    @Test func setUpPushSaysExactlyWhatsMissing() {
        #expect(PushSetup.missing(.init(), keyFileExists: false, phoneTokens: 0)
            == [.authKey, .teamID, .pushAppID, .phoneToken])
        let keyed = PushSetup.Credentials(keyID: "ABC123DEFG", teamID: "K85Z63QH48", keyPath: "/k.p8", appIDReady: true)
        #expect(PushSetup.missing(keyed, keyFileExists: false, phoneTokens: 1) == [.authKey])
        #expect(PushSetup.missing(keyed, keyFileExists: true, phoneTokens: 1).isEmpty)
    }
}
