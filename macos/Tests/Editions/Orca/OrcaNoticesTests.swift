#if os(macOS)
import Foundation
import Testing
@testable import Lostty

@MainActor
struct OrcaNoticesTests {
    @MainActor final class App {
        var now = Date(timeIntervalSince1970: 1_000_000)
        var pending: [(at: Date, work: @MainActor () -> Void)] = []
        var frontmost = false
        var setting = OrcaBannerSetting.needsYou
        var awaiting: Set<UUID> = []
        var waits: [UUID: PaneWait] = [:]
        var tickets: Set<UUID> = []
        var banners: [OrcaBanner] = []
        var shown: [TerminalNotice] = []

        /// Runs what's due by `seconds` from now, as the clock gets there.
        func advance(_ seconds: TimeInterval) {
            now += seconds
            let due = pending.filter { $0.at <= now }
            pending.removeAll { $0.at <= now }
            for item in due { item.work() }
        }
    }

    let app = App()
    let pane = UUID(), other = UUID()
    let project = ProjectLabel(project: "lostty", branch: "main")

    func make() -> OrcaNotices {
        let app = self.app
        var world = OrcaNotices.World()
        world.now = { app.now }
        world.schedule = { delay, work in app.pending.append((app.now + delay, work)) }
        world.isFrontmost = { app.frontmost }
        world.setting = { app.setting }
        world.awaiting = { app.awaiting.contains($0) }
        world.wait = { app.waits[$0] }
        world.action = { _ in "Run the tests" }
        world.holdsTicket = { app.tickets.contains($0) }
        world.describe = { _ in ("Fix the login", ProjectLabel(project: "lostty", branch: nil)) }
        world.banner = { app.banners.append($0) }
        return OrcaNotices(world)
    }

    func notice(_ pane: UUID, _ wait: PaneWait = .finished) -> TerminalNotice {
        TerminalNotice(
            pane: pane, title: "Fix the login", project: project,
            recap: RequestRecap(request: "Fix the login", reply: "Fixed it."), wait: wait)
    }

    func end(_ notices: OrcaNotices, _ notice: TerminalNotice) {
        app.awaiting.insert(notice.pane)
        notices.turnEnded(notice, at: app.now) { self.app.shown.append($0) }
    }

    /// Lets every task the notices started run.
    func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    // MARK: - Quiet window and cooldown

    @Test func aTurnEndIsNewsOnlyAfterTheQuietWindowAndOnlyIfTheAgentStillWaits() {
        let notices = make()
        end(notices, notice(pane))
        app.advance(1.4)
        #expect(app.shown.isEmpty)
        app.advance(0.1)
        #expect(app.shown.map(\.pane) == [pane])

        // It went on working inside the window: no notice.
        end(notices, notice(other))
        app.advance(1)
        app.awaiting.remove(other)
        app.advance(1)
        #expect(app.shown.map(\.pane) == [pane])
    }

    @Test func aPaneGetsOneNoticePerFiveSeconds() {
        let notices = make()
        end(notices, notice(pane))
        app.advance(1.5)
        end(notices, notice(pane))
        app.advance(1.5)
        #expect(app.shown.count == 1)
        // Another pane isn't held up by it.
        end(notices, notice(other))
        app.advance(1.5)
        #expect(app.shown.count == 2)
        app.advance(0.5)
        end(notices, notice(pane))
        app.advance(1.5)
        #expect(app.shown.count == 3)
    }

    @Test func aStopYouCausedIsNoNotice() {
        // An Esc sends no Stop: Codex's Interrupt only sets a finished wait.
        let notices = make()
        app.awaiting.insert(pane)
        app.waits[pane] = .finished
        notices.waitsChanged([pane: .finished])
        app.advance(5)
        #expect(app.shown.isEmpty)
        #expect(app.banners.isEmpty)
    }

    // MARK: - Ticket agents

    @Test func aTicketAgentsOrdinaryTurnEndIsNoNoticeButItsReviewIs() {
        let notices = make()
        app.tickets = [pane]
        end(notices, notice(pane))
        app.advance(2)
        #expect(app.shown.isEmpty)
        #expect(app.banners.isEmpty)

        app.advance(10)
        notices.ticketReported(.review(key: "TB-8", note: "Login fixed, tests pass."), from: pane)
        app.tickets = []
        end(notices, notice(pane))
        app.advance(2)
        #expect(app.shown.map(\.pane) == [pane])
        #expect(app.banners.map(\.title) == ["lostty / Fix the login - TB-8 ready for review"])
        #expect(app.banners.map(\.body) == ["Login fixed, tests pass."])
    }

    @Test func aBlockedTicketAndAFailedTicketAgentStillReachYou() {
        let notices = make()
        app.tickets = [pane, other]
        notices.ticketReported(.blocked(key: "TB-9", reason: "No staging key."), from: pane)
        end(notices, notice(pane))
        end(notices, notice(other, .failed))
        app.advance(2)
        #expect(Set(app.banners.map(\.title)) == [
            "lostty / Fix the login - TB-9 blocked", "lostty / Fix the login - failed",
        ])
    }

    @Test func aReportItsTurnEndDidntUseIsForgottenOnceTheAgentWorksAgain() {
        let notices = make()
        app.tickets = [pane]
        notices.waitsChanged([pane: .finished])
        notices.ticketReported(.review(key: "TB-8", note: "Done."), from: pane)
        // You watched it end its turn; then it worked again.
        notices.waitsChanged([:])
        end(notices, notice(pane))
        app.advance(2)
        #expect(app.shown.isEmpty)
    }

    // MARK: - Banners

    @Test func noBannerWhileLosttyIsInFrontButTheInAppNoticeStays() {
        let notices = make()
        app.frontmost = true
        end(notices, notice(pane, .failed))
        app.advance(2)
        #expect(app.shown.count == 1)
        #expect(app.banners.isEmpty)
    }

    @Test func theSettingPicksWhichBannersGoOut() {
        for (setting, expected) in [
            (OrcaBannerSetting.off, [String]()),
            (.needsYou, ["lostty / Fix the login - failed"]),
            (.all, ["lostty / Fix the login - finished", "lostty / Fix the login - failed"]),
        ] {
            let notices = make()
            app.setting = setting
            app.banners = []
            app.advance(10)
            end(notices, notice(pane))
            end(notices, notice(other, .failed))
            app.advance(2)
            #expect(Set(app.banners.map(\.title)) == Set(expected), "\(setting)")
        }
    }

    @Test func theDefaultSettingIsNeedsYouOnly() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: OrcaBannerSetting.key)
        defer { defaults.set(saved, forKey: OrcaBannerSetting.key) }
        defaults.removeObject(forKey: OrcaBannerSetting.key)
        #expect(OrcaBannerSetting.current == .needsYou)
    }

    @Test func aFinishedBannerCarriesLosttysRecap() {
        let notices = make()
        app.setting = .all
        end(notices, notice(pane))
        app.advance(2)
        #expect(app.banners.map(\.body) == ["You: Fix the login\nClaude: Fixed it."])
    }

    @Test func aPermissionAskGetsABannerSayingWhatItAsks() async {
        let notices = make()
        app.waits[pane] = .permission
        app.awaiting.insert(pane)
        notices.waitsChanged([pane: .permission])
        app.advance(1.5)
        await settle()
        #expect(app.banners == [OrcaBanner(
            pane: pane, project: ProjectLabel(project: "lostty", branch: nil), paneTitle: "Fix the login",
            outcome: .needsPermission, body: "Run the tests")])
        #expect(app.banners.first?.title == "lostty / Fix the login - needs permission")
        // An ask is no in-app notice: the pane's overlay says it.
        #expect(app.shown.isEmpty)
    }

    @Test func anAskAnsweredInsideTheQuietWindowIsNoBanner() async {
        let notices = make()
        app.waits[other] = .question
        app.awaiting.insert(other)
        notices.waitsChanged([other: .question])
        app.waits[other] = nil
        notices.waitsChanged([:])
        app.advance(2)
        await settle()
        #expect(app.banners.isEmpty)
    }

    @Test func clickingABannerOpensItsPane() {
        let banner = OrcaBanner(pane: pane, project: nil, paneTitle: "", outcome: .finished, body: "")
        #expect(banner.title == "Terminal - finished")
        #expect(OrcaBanner.pane(in: banner.userInfo) == pane)
        #expect(OrcaBanner.pane(in: ["surface": pane.uuidString]) == nil)
        #expect(OrcaBanner.pane(in: ["lostty": "guard", "pane": pane.uuidString]) == nil)
    }
}
#endif
