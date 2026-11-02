#if os(macOS)
import Foundation
import Testing
@testable import Lostty

@MainActor
struct OrcaBoardTests {
    private let project = UUID(), login = UUID(), billing = UUID(), manager = UUID(), agent = UUID(), other = UUID()
    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("orca-board-\(UUID().uuidString)/board.json")

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 2026-11-02 is a Monday.
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private var textberry: CanvasModel {
        var model = CanvasModel()
        model.addZone(CanvasZone(id: project, frame: CGRect(x: 0, y: 0, width: 4000, height: 2000), name: "Textberry"))
        model.addZone(CanvasZone(
            id: login, frame: CGRect(x: 100, y: 100, width: 1000, height: 1000), name: "Login", parent: project))
        model.addZone(CanvasZone(
            id: billing, frame: CGRect(x: 1200, y: 100, width: 1000, height: 1000), name: "Billing", parent: project))
        model.updateZone(project) { $0.manager = manager }
        return model
    }

    private func ticket(_ key: String, in zone: UUID? = nil, _ state: CanvasTicket.State = .queued, pane: UUID? = nil) -> CanvasTicket {
        var ticket = CanvasTicket(key: key, summary: "Summary of \(key)", zone: zone ?? login)
        if state != .queued { ticket.move(to: .working, by: .lostty(agent: pane ?? agent)) }
        switch state {
        case .review, .blocked: ticket.move(to: state, note: "note", by: .agent(domain: zone ?? login))
        case .done: ticket.move(to: .done, by: .owner)
        case .queued, .working: break
        }
        return ticket
    }

    // MARK: Silent stop

    @Test func aTurnEndingOnAnUnreportedTicketMarksItOnceAndAQuestionOrPermissionDoesNot() {
        let stops = OrcaSilentStops()
        let tickets = [ticket("TB-7", .working)]
        #expect(stops.turnEnded(agent, wait: .permission, tickets: tickets) == nil)
        #expect(stops.turnEnded(agent, wait: .question, tickets: tickets) == nil)
        #expect(stops.byPane.isEmpty)
        #expect(stops.turnEnded(agent, wait: .finished, tickets: tickets)?.key == "TB-7")
        #expect(stops.byPane == [agent: "TB-7"])
        #expect(stops.turnEnded(agent, wait: .finished, tickets: tickets) == nil)
        #expect(stops.turnEnded(other, wait: .finished, tickets: tickets) == nil)
    }

    @Test func aReportOrNewWorkClearsTheMarkAndTheNextSilentEndMarksAgain() {
        let stops = OrcaSilentStops()
        let working = [ticket("TB-7", .working)]
        stops.turnEnded(agent, wait: .finished, tickets: working)
        #expect(stops.refresh(tickets: working, working: { _ in false }).isEmpty)
        #expect(stops.refresh(tickets: working, working: { $0 == agent }) == [agent])
        #expect(stops.byPane.isEmpty)
        #expect(stops.turnEnded(agent, wait: .finished, tickets: working)?.key == "TB-7")
        #expect(stops.refresh(tickets: [ticket("TB-7", .review)], working: { _ in false }) == [agent])
        #expect(stops.byPane.isEmpty)
    }

    @Test func theManagersLineIsShortAndPointsAtTheBoard() {
        let line = OrcaSilentStops.line("TB-7", feature: "Login")
        #expect(line == "Lostty: TB-7 · Login stopped without reporting. Run `lostty +ticket show TB-7`.")
    }

    // MARK: After

    @Test func anAddCarriesItsAfterKeyToTheAppAndCoreReadsTheRest() {
        let (json, after) = OrcaAfter.split(#"["add","Login","Logout","Details","--after","tb-6"]"#)
        #expect(after == "TB-6")
        #expect(TicketReport(json: json) == .add(feature: "Login", summary: "Logout", details: "Details"))
        let plain = #"["review","TB-7","Done"]"#
        #expect(OrcaAfter.split(plain) == (plain, nil))
        #expect(OrcaAfter.split(#"["review","TB-7","--after","TB-6"]"#).after == nil)
    }

    @Test func aTicketStaysQueuedUntilTheOneItsAfterIsDoneThenGoesIn() {
        let after = ["TB-7": "TB-6"]
        var tickets = [ticket("TB-6", in: billing, .working, pane: other), ticket("TB-7")]
        #expect(OrcaAfter.held(tickets, after: after) == ["TB-7"])
        #expect(TicketQueue.next(
            in: login, of: OrcaAfter.released(tickets, after: after), autoStart: true, startedByHand: []) == nil)
        tickets[0] = ticket("TB-6", in: billing, .review, pane: other)
        #expect(OrcaAfter.held(tickets, after: after) == ["TB-7"])
        tickets[0] = ticket("TB-6", in: billing, .done, pane: other)
        #expect(OrcaAfter.held(tickets, after: after).isEmpty)
        #expect(TicketQueue.next(
            in: login, of: OrcaAfter.released(tickets, after: after), autoStart: true, startedByHand: [])?.key == "TB-7")
    }

    @Test func aDeletedDependencyLetsTheTicketGoAndTheOthersInItsFeatureStillQueue() {
        let after = ["TB-7": "TB-6"]
        #expect(OrcaAfter.held([ticket("TB-7")], after: after).isEmpty)
        let tickets = [ticket("TB-6", in: billing), ticket("TB-7"), ticket("TB-8")]
        #expect(TicketQueue.next(
            in: login, of: OrcaAfter.released(tickets, after: after), autoStart: true, startedByHand: [])?.key == "TB-8")
    }

    // MARK: Schedules

    @Test func eachPresetFindsItsLatestAndNextSlot() {
        let now = at(2, 10, 20)
        let hourly = OrcaRepeat(kind: .hourly, minute: 15)
        #expect(hourly.latest(atOrBefore: now, calendar: calendar) == at(2, 10, 15))
        #expect(hourly.next(after: now, calendar: calendar) == at(2, 11, 15))
        let daily = OrcaRepeat(kind: .daily, hour: 9, minute: 0)
        #expect(daily.latest(atOrBefore: now, calendar: calendar) == at(2, 9))
        #expect(daily.next(after: now, calendar: calendar) == at(3, 9))
        #expect(daily.latest(atOrBefore: at(2, 9), calendar: calendar) == at(2, 9))
        let weekdays = OrcaRepeat(kind: .weekdays, hour: 9, minute: 0)
        #expect(weekdays.latest(atOrBefore: at(1, 12), calendar: calendar) == at(30, 9, month: 10))
        #expect(weekdays.next(after: at(6, 12), calendar: calendar) == at(9, 9))
        let weekly = OrcaRepeat(kind: .weekly, hour: 9, minute: 30, weekday: 4)
        #expect(weekly.next(after: now, calendar: calendar) == at(4, 9, 30))
        #expect(weekly.latest(atOrBefore: now, calendar: calendar) == at(28, 9, 30, month: 10))
    }

    private func schedule(_ every: OrcaRepeat, made: Date, precheck: String = "") -> OrcaSchedule {
        var schedule = OrcaScheduleClock.schedule(every, on: ticket("TB-5"), now: made, calendar: calendar)
        schedule.precheck = precheck
        return schedule
    }

    @Test func aSlotFiresOnceAndASecondTickInTheSameSlotWaits() {
        let daily = schedule(OrcaRepeat(kind: .daily, hour: 9), made: at(1, 12))
        #expect(daily.nextRun == at(2, 9))
        #expect(OrcaScheduleClock.step(daily, now: at(2, 8, 59), calendar: calendar).0 == .wait)
        let (first, after) = OrcaScheduleClock.step(daily, now: at(2, 9, 1), calendar: calendar)
        #expect(first == .fire(slot: at(2, 9)))
        #expect(after.nextRun == at(3, 9))
        var again = after
        again.nextRun = at(2, 9)
        #expect(OrcaScheduleClock.step(again, now: at(2, 9, 2), calendar: calendar).0 == .wait)
    }

    @Test func aMacAsleepThroughManySlotsRunsOnlyTheLatestOnceWithinTwelveHours() {
        let hourly = schedule(OrcaRepeat(kind: .hourly, minute: 0), made: at(2, 1, 30))
        let (step, next) = OrcaScheduleClock.step(hourly, now: at(2, 6, 40), calendar: calendar)
        #expect(step == .fire(slot: at(2, 6)))
        #expect(OrcaScheduleClock.step(next, now: at(2, 6, 41), calendar: calendar).0 == .wait)
        let daily = schedule(OrcaRepeat(kind: .daily, hour: 9), made: at(1, 12))
        #expect(OrcaScheduleClock.step(daily, now: at(2, 20, 59), calendar: calendar).0 == .fire(slot: at(2, 9)))
        let (late, skipped) = OrcaScheduleClock.step(daily, now: at(2, 21, 3), calendar: calendar)
        #expect(late == .missed(slot: at(2, 9)))
        #expect(skipped.nextRun == at(3, 9))
    }

    private func scheduler(
        _ store: OrcaBoardStore, now: Date, passes: Bool = true, on: Bool = true, ran: ((String) -> Void)? = nil
    ) -> OrcaScheduler {
        OrcaScheduler(
            store: store, now: { now }, calendar: calendar,
            precheck: { command, _ in ran?(command); return passes }, isOn: { on })
    }

    private func tick(_ scheduler: OrcaScheduler, tickets: [CanvasTicket], keys: inout [String]) async -> [CanvasTicket] {
        var board = tickets
        var number = 100
        var added: [String] = []
        await scheduler.tick(
            tickets: { board }, zone: { ($0 == login || $0 == billing, "/tmp") },
            add: { run in
                number += 1
                var ticket = run
                ticket.key = "TB-\(number)"
                board.append(ticket)
                added.append("TB-\(number)")
                return "TB-\(number)"
            })
        keys = added
        return board
    }

    @Test func theLaunchRunAddsTheMissedTicketToItsZoneAndTheNextTickAddsNothing() async {
        let store = OrcaBoardStore(file: file)
        store.put(schedule(OrcaRepeat(kind: .daily, hour: 9), made: at(1, 12)))
        var keys: [String] = []
        let board = await tick(scheduler(store, now: at(2, 15)), tickets: [ticket("TB-5")], keys: &keys)
        #expect(keys == ["TB-101"])
        let run = board.first { $0.key == "TB-101" }
        #expect(run?.summary == "Summary of TB-5" && run?.zone == login && run?.state == .queued)
        #expect(store.schedules.first?.lastTicket == "TB-101")
        _ = await tick(scheduler(store, now: at(2, 15, 1)), tickets: board, keys: &keys)
        #expect(keys.isEmpty)
    }

    @Test func aFailingPrecheckOrTheSwitchOffAddsNothing() async {
        let store = OrcaBoardStore(file: file)
        store.put(schedule(OrcaRepeat(kind: .daily, hour: 9), made: at(1, 12), precheck: "test -f ready"))
        var keys: [String] = []
        var ran: [String] = []
        _ = await tick(scheduler(store, now: at(2, 15), on: false), tickets: [], keys: &keys)
        #expect(keys.isEmpty && store.schedules.first?.lastSlot == nil)
        _ = await tick(scheduler(store, now: at(2, 15), passes: false, ran: { ran.append($0) }), tickets: [], keys: &keys)
        #expect(keys.isEmpty && ran == ["test -f ready"])
        #expect(store.schedules.first?.lastSlot == at(2, 9))
        _ = await tick(scheduler(store, now: at(3, 9, 1), passes: true), tickets: [], keys: &keys)
        #expect(keys == ["TB-101"])
    }

    @Test func aRunStillQueuedOrWorkingHoldsTheNextOne() async {
        let store = OrcaBoardStore(file: file)
        var hourly = schedule(OrcaRepeat(kind: .hourly, minute: 0), made: at(2, 8, 30))
        hourly.lastTicket = "TB-50"
        store.put(hourly)
        var keys: [String] = []
        _ = await tick(scheduler(store, now: at(2, 9, 1)), tickets: [ticket("TB-50", .working)], keys: &keys)
        #expect(keys.isEmpty)
        _ = await tick(scheduler(store, now: at(2, 10, 1)), tickets: [ticket("TB-50", .review)], keys: &keys)
        #expect(keys == ["TB-101"])
    }

    @Test func schedulesAndAfterLinksComeBackFromTheEditionsFile() {
        let store = OrcaBoardStore(file: file)
        let daily = schedule(OrcaRepeat(kind: .weekly, hour: 7, minute: 45, weekday: 6), made: at(1, 12), precheck: "true")
        store.put(daily)
        store.setAfter("TB-7", waitsFor: "TB-6")
        let reread = OrcaBoardStore(file: file)
        #expect(reread.schedules == [daily])
        #expect(reread.after == ["TB-7": "TB-6"])
        #expect(reread.schedule(of: "TB-5")?.id == daily.id)
        reread.prune(keeping: [ticket("TB-6")])
        #expect(OrcaBoardStore(file: file).after.isEmpty)
    }

    @Test func thePrecheckPassesOnlyOnExitZero() async {
        #expect(await OrcaPrecheck.run("exit 0", in: "/tmp"))
        #expect(await OrcaPrecheck.run("exit 3", in: "/tmp") == false)
        #expect(await OrcaPrecheck.run("sleep 5", in: nil, timeout: 0.2) == false)
    }

    // MARK: Tether

    private func card(_ pane: UUID, at x: CGFloat) -> OrcaTether.Card {
        OrcaTether.Card(id: UUID(), frame: CGRect(x: x, y: 0, width: 100, height: 50), panes: [pane])
    }

    @Test func theTetherRunsFromTheManagersCardToEachWorkingCardInItsStateColor() {
        let hub = card(manager, at: 0), worker = card(agent, at: 400), biller = card(other, at: 800)
        let idle = card(UUID(), at: 1200)
        let cards = [hub, worker, biller, idle]
        let tickets = [
            ticket("TB-7", .working), ticket("TB-6", .review), ticket("TB-9", in: billing, .blocked, pane: other),
            ticket("TB-3", .done), ticket("TB-4"),
        ]
        let lines = OrcaTether.lines(for: hub.id, cards: cards, model: textberry, tickets: tickets, stopped: [])
        #expect(lines == [
            OrcaTether.Line(from: CGPoint(x: 50, y: 25), to: CGPoint(x: 450, y: 25), mark: .working),
            OrcaTether.Line(from: CGPoint(x: 50, y: 25), to: CGPoint(x: 850, y: 25), mark: .blocked),
        ])
        #expect(OrcaTether.lines(for: worker.id, cards: cards, model: textberry, tickets: tickets, stopped: []) == lines)
        #expect(OrcaTether.lines(for: idle.id, cards: cards, model: textberry, tickets: tickets, stopped: []).isEmpty)
        let stopped = OrcaTether.lines(for: hub.id, cards: cards, model: textberry, tickets: tickets, stopped: ["TB-7"])
        #expect(stopped.first?.mark == .stopped)
    }

    @Test func noManagerOrAManagerOffTheCanvasDrawsNoTether() {
        var model = textberry
        model.updateZone(project) { $0.manager = nil }
        let worker = card(agent, at: 400)
        #expect(OrcaTether.lines(
            for: worker.id, cards: [worker], model: model, tickets: [ticket("TB-7", .working)], stopped: []).isEmpty)
        #expect(OrcaTether.lines(
            for: worker.id, cards: [worker], model: textberry, tickets: [ticket("TB-7", .working)], stopped: []).isEmpty)
    }
}
#endif
