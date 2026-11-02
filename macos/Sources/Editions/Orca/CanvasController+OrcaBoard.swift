#if os(macOS)
import AppKit
import Combine

/// The Orca edition's board on the canvas: silent stops, `--after`,
/// scheduled tickets and the crew tether. Core's canvas calls in here.
extension CanvasController {
    /// Starts the board's watchers once the canvas is made: silent stops
    /// clear when their agent works again, and schedules tick every 60 s,
    /// the first time just after launch.
    func orcaStartBoard() {
        let runtime = OrcaBoardRuntime.shared
        guard runtime.cancellables.isEmpty else { return }
        ClaudeRuntime.shared.$phases
            .sink { [weak self] phases in
                guard let self else { return }
                orcaClearSilentStops(tickets, working: { !(phases[$0] ?? .off).isOff })
            }
            .store(in: &runtime.cancellables)
        OrcaSilentStops.shared.$byPane
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.relistTickets() }
            }
            .store(in: &runtime.cancellables)
        runtime.timer = Timer.scheduledTimer(withTimeInterval: OrcaScheduleClock.tick, repeats: true) { _ in
            MainActor.assumeIsolated { CanvasController.shared?.orcaScheduleTick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.orcaScheduleTick() }
    }

    /// Core's `setTickets` hands over the old and new tickets: the managers
    /// hear of tickets moved, silent stops reported since clear, links of
    /// tickets gone go, and the tether follows.
    func orcaTicketsChanged(from old: [CanvasTicket], to new: [CanvasTicket]) {
        orcaTellManagers(from: old, to: new)
        orcaClearSilentStops(new, working: { !ClaudeRuntime.shared.phase($0).isOff })
        OrcaBoardStore.shared.prune(keeping: new)
        orcaUpdateTether(tickets: new)
    }

    // MARK: Silent stop

    /// Pane `pane`'s agent ended its turn: a working ticket it never
    /// reported is a silent stop. Its row and card show it, its manager
    /// hears one line, the owner gets a notice. Nothing is typed into it.
    func orcaTurnEnded(_ pane: UUID) {
        guard let ticket = OrcaSilentStops.shared.turnEnded(
            pane, wait: ClaudeRuntime.shared.waits[pane], tickets: tickets), let key = ticket.key else { return }
        let feature = ticket.zone.flatMap { model.zone($0)?.name } ?? "To assign"
        orcaTellManager(of: ticket, OrcaSilentStops.line(key, feature: feature))
        let card = cards.first { $0.surfaceTree.contains { $0.id == pane } }
        LosttyNotifications.shared.post(LosttyNotification(
            kind: .silentStop(pane: pane),
            title: "\(key) stopped without reporting",
            detail: "\(card.map { CanvasModel.noticeTitle($0.title) } ?? feature) ended its turn on \(feature) "
                + "without review or blocked. It may be asking you something in its terminal.",
            actionTitle: card == nil ? nil : "Show",
            action: { [weak self, weak card] in if let card { self?.zoom(toCard: card.id) } }))
        orcaUpdateTether()
    }

    private func orcaClearSilentStops(_ tickets: [CanvasTicket], working: (UUID) -> Bool) {
        for pane in OrcaSilentStops.shared.refresh(tickets: tickets, working: working) {
            LosttyNotifications.shared.dismiss(kind: .silentStop(pane: pane))
        }
    }

    // MARK: After

    /// A `lostty +ticket` user var: the report Core applies, and for an add
    /// with `--after`, the link from the new ticket to the one it waits for.
    func orcaReported(json: String, from pane: UUID) {
        let (core, after) = OrcaAfter.split(json)
        guard let report = TicketReport(json: core) else { return }
        let before = Set(tickets.compactMap(\.key))
        ticketReported(report, from: pane)
        guard let after, case .add = report,
              let key = tickets.compactMap(\.key).first(where: { !before.contains($0) }) else { return }
        guard tickets.contains(where: { $0.key == after }) else {
            orcaTell(pane, "Lostty: there's no ticket \(after), so \(key) doesn't wait for one.")
            return
        }
        OrcaBoardStore.shared.setAfter(key, waitsFor: after)
        relistTickets()
    }

    /// `tickets` without those waiting for a ticket not done yet, for the
    /// queue to pick the next from.
    func orcaReleased(_ tickets: [CanvasTicket]) -> [CanvasTicket] {
        OrcaAfter.released(tickets, after: OrcaBoardStore.shared.after)
    }

    // MARK: Scheduled tickets

    /// One tick of the schedules: each slot due adds its ticket to its
    /// zone's board, where auto-start delivers it.
    func orcaScheduleTick() {
        let scheduler = OrcaBoardRuntime.shared.scheduler
        Task { @MainActor [weak self] in
            await scheduler.tick(
                tickets: { self?.tickets ?? [] },
                zone: { id in (self?.model.zone(id) != nil, self?.model.startFolder(ofZone: id)) },
                add: { run in self?.orcaAddScheduled(run) })
        }
    }

    private func orcaAddScheduled(_ run: CanvasTicket) -> String? {
        guard let zone = run.zone, model.zone(zone) != nil else { return nil }
        var ticket = run
        let key = nextTicketKey(in: zone, take: true)
        ticket.key = key
        setTickets(tickets + [ticket])
        return key
    }

    /// The repeat on ticket `key`, or none.
    func orcaSetRepeat(_ every: OrcaRepeat?, precheck: String? = nil, on key: String) {
        let store = OrcaBoardStore.shared
        let old = store.schedule(of: key)
        guard let every else {
            if let old { store.remove(old.id) }
            return
        }
        guard let ticket = tickets.first(where: { $0.key == key }), ticket.zone != nil else { return }
        var schedule = OrcaScheduleClock.schedule(every, on: ticket, now: Date(), calendar: .current, keeping: old)
        if let precheck { schedule.precheck = precheck }
        store.put(schedule)
    }

    // MARK: Crew tether

    /// The pointer moved over the canvas: the tether shows for the card
    /// under it, else the focused one.
    func orcaTetherHover(at point: NSPoint) {
        let inDocument = scrollView.document.convert(point, from: nil)
        let over = scrollView.documentVisibleRect.contains(inDocument) && !surface.floats(at: point)
            ? model.card(at: inDocument) : nil
        let hovered = over.flatMap { id in cards.contains { $0.id == id } ? id : nil }
        let runtime = OrcaBoardRuntime.shared
        guard hovered != runtime.hovered || hovered != nil else { return }
        runtime.hovered = hovered
        orcaUpdateTether()
    }

    /// Draws the tether of the hovered or focused card's crew, or none.
    func orcaUpdateTether(tickets: [CanvasTicket]? = nil) {
        let runtime = OrcaBoardRuntime.shared
        let view = runtime.tether
        if view.superview !== surface.zones.labels { surface.zones.labels.addSubview(view) }
        let subject = runtime.hovered ?? focusedCard?.id
        let frames = cards.compactMap { card in
            model.card(card.id).map { OrcaTether.Card(id: card.id, frame: $0.frame, panes: card.surfaceTree.map(\.id)) }
        }
        let lines = subject.map {
            OrcaTether.lines(
                for: $0, cards: frames, model: model, tickets: tickets ?? self.tickets,
                stopped: Set(OrcaSilentStops.shared.byPane.values))
        } ?? []
        view.show(lines, zoom: scrollView.magnification)
    }
}

/// The board's edition state the canvas extension can't hold.
@MainActor
final class OrcaBoardRuntime {
    static let shared = OrcaBoardRuntime()

    var cancellables: Set<AnyCancellable> = []
    var timer: Timer?
    let scheduler = OrcaScheduler(store: .shared)
    let tether = OrcaTetherView()
    /// The terminal card under the pointer.
    var hovered: UUID?
}
#endif
