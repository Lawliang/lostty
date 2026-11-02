#if os(macOS)
import AppKit
import Combine
import UserNotifications

/// What a notice says an agent did, in Orca's words.
enum AgentNoticeOutcome: Equatable {
    case needsPermission, needsInput, failed, finished
    /// A ticket's agent reported it: the turn end that matters for a
    /// ticket (Orca: a worker's ordinary "done" is the coordinator's news).
    case review(ticket: String), blocked(ticket: String)

    init(_ wait: PaneWait) {
        switch wait {
        case .permission: self = .needsPermission
        case .question: self = .needsInput
        case .failed: self = .failed
        case .finished: self = .finished
        }
    }

    var words: String {
        switch self {
        case .needsPermission: "needs permission"
        case .needsInput: "needs input"
        case .failed: "failed"
        case .finished: "finished"
        case .review(let ticket): "\(ticket) ready for review"
        case .blocked(let ticket): "\(ticket) blocked"
        }
    }

    /// Anything but a plain finished turn waits on the owner.
    var needsYou: Bool { self != .finished }
}

/// Which agent notices reach macOS's banners while Lostty isn't the front
/// app. Inside Lostty nothing changes.
enum OrcaBannerSetting: String, CaseIterable {
    case off, needsYou, all

    static let key = "OrcaAttentionBanners"

    static var current: OrcaBannerSetting {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .needsYou }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .needsYou: "Needs You Only"
        case .all: "All"
        }
    }

    func allows(_ outcome: AgentNoticeOutcome) -> Bool {
        switch self {
        case .off: false
        case .needsYou: outcome.needsYou
        case .all: true
        }
    }
}

/// One macOS banner for a pane's agent. Clicking it zooms to the card.
struct OrcaBanner: Equatable {
    static let kind = "orca-attention"

    let pane: UUID
    let title: String
    let body: String

    /// Orca's title, "lostty / Fix the login - needs permission": the
    /// project, the pane, then what happened.
    init(pane: UUID, project: ProjectLabel?, paneTitle: String, outcome: AgentNoticeOutcome, body: String) {
        self.pane = pane
        let name = paneTitle.isEmpty ? "Terminal" : paneTitle
        title = "\(project.map { "\($0.project) / " } ?? "")\(name) - \(outcome.words)"
        self.body = body
    }

    /// Lostty's recap: the request, then the agent's reply.
    static func body(_ recap: RequestRecap) -> String {
        [recap.request.map { "You: \($0)" }, recap.reply.map { "Claude: \($0)" }].compactMap { $0 }.joined(separator: "\n")
    }

    var userInfo: [AnyHashable: Any] { ["lostty": Self.kind, "pane": pane.uuidString] }

    /// The pane a clicked banner is for; nil for anyone else's.
    static func pane(in userInfo: [AnyHashable: Any]) -> UUID? {
        guard userInfo["lostty"] as? String == kind, let pane = userInfo["pane"] as? String else { return nil }
        return UUID(uuidString: pane)
    }

    /// Posts it, silent, in place of the pane's last one.
    func post() {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = userInfo
        content.threadIdentifier = Self.kind
        let request = UNNotificationRequest(identifier: "\(Self.kind)-\(pane.uuidString)", content: content, trigger: nil)
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            center.add(request)
        }
    }

    /// A banner's click (the app delegate's first look): its card, zoomed
    /// to. False for a notification that isn't one.
    static func handle(_ response: UNNotificationResponse) -> Bool {
        guard let pane = pane(in: response.notification.request.content.userInfo) else { return false }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return true }
        DispatchQueue.main.async { MainActor.assumeIsolated { open(pane) } }
        return true
    }

    @MainActor static func open(_ pane: UUID) {
        guard let surface = (NSApp.delegate as? AppDelegate)?.findSurface(forUUID: pane) else { return }
        let controllers: [BaseTerminalController] = TerminalController.all + CanvasController.allCards
        guard let controller = controllers.first(where: { $0.surfaceTree.contains(surface) }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
        if let card = controller as? CardController { card.canvas?.zoom(to: card) }
        controller.focusSurface(surface)
    }
}

/// The menu bar's Agent Banners ▸ Off / Needs You Only / All.
@MainActor
final class OrcaBannerMenu: NSObject {
    static let shared = OrcaBannerMenu()

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Agent Banners When Lostty Is Behind", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for setting in OrcaBannerSetting.allCases {
            let choice = NSMenuItem(title: setting.title, action: #selector(choose(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = setting.rawValue
            choice.state = setting == .current ? .on : .off
            submenu.addItem(choice)
        }
        item.submenu = submenu
        item.toolTip = "A macOS banner when an agent needs you while another app is in front. Clicking it zooms to the card."
        return item
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let setting = OrcaBannerSetting(rawValue: raw) else { return }
        OrcaBannerSetting.current = setting
    }
}

/// Orca's notification policy for agent notices, in the app and as
/// banners: nothing for a stop you caused, nothing inside the quiet window
/// after a turn ends (the agent may go on), one per pane per cooldown, and
/// a ticket's agent only when it reports review or blocked. A banner only
/// while Lostty isn't the front app, as `OrcaBannerSetting` allows.
@MainActor
final class OrcaNotices {
    typealias Scheduler = (TimeInterval, @escaping @MainActor () -> Void) -> Void

    static let shared = OrcaNotices()
    static let cooldown: TimeInterval = 5
    static let quietWindow: TimeInterval = 1.5

    /// What the policy reads of the app; the defaults read the live one.
    struct World {
        var now: () -> Date = Date.init
        var schedule: Scheduler = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
        }
        var isFrontmost: @MainActor () -> Bool = { NSApp.isActive }
        var setting: @MainActor () -> OrcaBannerSetting = { OrcaBannerSetting.current }
        /// Still "Ready for response": not seen, not working again.
        var awaiting: @MainActor (UUID) -> Bool = { ClaudeRuntime.shared.awaiting.contains($0) }
        var wait: @MainActor (UUID) -> PaneWait? = { ClaudeRuntime.shared.waits[$0] }
        /// What a waiting agent asks to do.
        var action: @MainActor (UUID) -> String? = { ClaudeRuntime.shared.actions[$0] }
        /// Holds a ticket it works on (`TicketQueue.working`).
        var holdsTicket: @MainActor (UUID) -> Bool = { pane in
            CanvasController.shared.map { TicketQueue.working($0.tickets)[pane] != nil } ?? false
        }
        /// A pane's title and project, for an ask's banner.
        var describe: @MainActor (UUID) async -> (title: String, project: ProjectLabel?) = { pane in
            guard let surface = (NSApp.delegate as? AppDelegate)?.findSurface(forUUID: pane) else { return ("", nil) }
            let title = TerminalNotices.title(surface.title)
            let pwd = SkinsRuntime.shared.manager.panes[pane]?.pwd
            let project = await Task.detached(priority: .utility) { pwd.flatMap { ProjectLabel.read(pwd: $0) } }.value
            return (title, project)
        }
        /// Nil posts real banners, once `start` ran.
        var banner: (@MainActor (OrcaBanner) -> Void)?
    }

    private let world: World
    private var started = false
    private var lastNotice: [UUID: Date] = [:]
    /// Review or blocked reports, each for its agent's next turn end.
    private var reported: [UUID: (outcome: AgentNoticeOutcome, note: String)] = [:]
    private var waits: [UUID: PaneWait] = [:]
    private var watch: AnyCancellable?

    init(_ world: World = World()) {
        self.world = world
    }

    /// Follows the agents' asks, and posts real banners. Once, at launch.
    func start() {
        guard !started else { return }
        started = true
        watch = ClaudeRuntime.shared.$waits.sink { [weak self] in self?.waitsChanged($0) }
    }

    /// A pane's request ended and `TerminalNotices` read its recap: `show`
    /// puts up the in-app notice when the policy lets it, `at` is when the
    /// turn ended. A stop you caused never gets here: an Esc sends no Stop.
    func turnEnded(_ notice: TerminalNotice, at: Date, show: @escaping (TerminalNotice) -> Void) {
        let pane = notice.pane
        let outcome: AgentNoticeOutcome
        var body = OrcaBanner.body(notice.recap)
        if let report = reported.removeValue(forKey: pane) {
            outcome = report.outcome
            body = report.note
        } else if notice.wait == .finished, world.holdsTicket(pane) {
            return
        } else {
            outcome = AgentNoticeOutcome(notice.wait)
        }
        afterQuiet(from: at) { [self] in
            guard world.awaiting(pane), admit(pane) else { return }
            show(notice)
            offer(OrcaBanner(pane: pane, project: notice.project, paneTitle: notice.title, outcome: outcome, body: body), outcome)
        }
    }

    /// A ticket's agent reported review or blocked: its next turn end says so.
    func ticketReported(_ report: TicketReport, from pane: UUID) {
        switch report {
        case .review(let key, let note): reported[pane] = (.review(ticket: key), note)
        case .blocked(let key, let reason): reported[pane] = (.blocked(ticket: key), reason)
        default: break
        }
    }

    /// Agents that began asking (permission, a question): a banner, no
    /// in-app notice (the pane's Ready overlay says it). A finished or
    /// interrupted turn is `turnEnded`'s. An agent working again forgets
    /// a report its last turn end didn't use (that pane was in view).
    func waitsChanged(_ next: [UUID: PaneWait]) {
        let now = world.now()
        let began = next.filter { $0.value.asksOwner && waits[$0.key] != $0.value }
        for pane in waits.keys where next[pane] == nil { reported[pane] = nil }
        waits = next
        for (pane, wait) in began {
            let outcome = AgentNoticeOutcome(wait)
            afterQuiet(from: now) { [self] in
                guard world.wait(pane) == wait, world.awaiting(pane), wantsBanner(outcome), admit(pane) else { return }
                let action = world.action(pane) ?? ""
                Task { [self] in
                    let (title, project) = await world.describe(pane)
                    offer(OrcaBanner(pane: pane, project: project, paneTitle: title, outcome: outcome, body: action), outcome)
                }
            }
        }
    }

    private func afterQuiet(from at: Date, _ work: @escaping @MainActor () -> Void) {
        world.schedule(max(0, at.addingTimeInterval(Self.quietWindow).timeIntervalSince(world.now())), work)
    }

    /// One notice per pane per cooldown.
    private func admit(_ pane: UUID) -> Bool {
        let now = world.now()
        if let last = lastNotice[pane], now.timeIntervalSince(last) < Self.cooldown { return false }
        lastNotice[pane] = now
        return true
    }

    private func wantsBanner(_ outcome: AgentNoticeOutcome) -> Bool {
        !world.isFrontmost() && world.setting().allows(outcome)
    }

    private func offer(_ banner: OrcaBanner, _ outcome: AgentNoticeOutcome) {
        guard wantsBanner(outcome) else { return }
        if let post = world.banner {
            post(banner)
        } else if started {
            banner.post()
        }
    }
}
#endif
