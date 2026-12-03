#if os(macOS)
import AppKit

/// The zone board's side of the canvas: Start and Send back from the
/// tickets panels, and typing each feature's next ticket into its agent.
/// What decides is TicketQueue's and TicketDelivery's; this reads the
/// panes and writes through `setTickets`.
extension CanvasController {
    /// How often Lostty looks again while a ticket may start and no pane
    /// can take it: a Claude just started, or input typed and cleared,
    /// sends no signal.
    static let deliveryRetry: TimeInterval = 2

    /// Start on a queued ticket: it goes in when its feature's agent is
    /// free, auto-start or not. Not undoable: it types into a terminal.
    func start(_ key: String) {
        guard startedByHand.insert(key).inserted else { return }
        relistTickets()
        deliverSoon()
    }

    /// Send back on a ticket in review or blocked: queued at the front of
    /// its feature's queue with the owner's `note`, and started. Not
    /// undoable: it types into a terminal.
    func sendBack(_ key: String, note: String) {
        guard let sent = TicketQueue.sendingBack(key, note: note, in: tickets) else { return }
        startedByHand.insert(key)
        setTickets(sent)
    }

    /// A user var from pane `pane`: a `lostty +ticket` report or a
    /// `lostty +agent` request, parsed here, at the boundary. Anything
    /// else, or one that doesn't parse, is ignored.
    static func userVarChanged(_ pane: UUID, name: String, value: String) {
        if name == OrcaVisual.userVar { shared?.orcaOpenVisual(value, from: pane) }
        if name == AgentRequest.userVar, let request = AgentRequest(json: value) {
            shared?.agentRequested(request, from: pane)
        }
        guard name == TicketReport.userVar else { return }
        shared?.orcaReported(json: value, from: pane)
    }

    /// Applied when the pane's role may make it (`TicketQueue.applying`);
    /// else the pane is told why with news, since the CLI can't hear back. A
    /// pane in a zone that says what it works on adds that to its claims,
    /// and its card's title shows it.
    func ticketReported(_ report: TicketReport, from pane: UUID) {
        if case .working(let feature) = report {
            guard membership.panes.zones[pane] != nil else { return }
            setClaims(CanvasModel.claimed(featureClaims[pane] ?? [], adding: feature), of: pane)
            return
        }
        let actor = model.ticketRole(of: pane, panes: membership.panes)
        guard let actor, let reported = TicketQueue.applying(
            report, from: actor, to: tickets, in: model, newKey: { nextTicketKey(in: $0, take: true) }) else {
            orcaReportRefused(report, actor: actor, from: pane)
            return
        }
        setTickets(reported)
        OrcaNotices.shared.ticketReported(report, from: pane)
    }

    /// Whether `ticket`'s project starts its tickets without Start.
    func autoStarts(_ ticket: CanvasTicket) -> Bool {
        ticket.zone.flatMap(model.projectZone).flatMap { model.zone($0)?.autoStart } ?? false
    }

    /// Each terminal card's title bar shows the key of the ticket working
    /// in one of its panes.
    func showTicketKeys() {
        let working = TicketQueue.working(tickets)
        for card in cards {
            let key = card.surfaceTree.lazy.compactMap { working[$0.id] }.first
            if card.ticketKey != key { card.ticketKey = key }
        }
    }

    /// Pane `pane`'s conversation ended (cleared, or Claude quit): what it
    /// claimed and its recap's title go, as the next one doesn't remember
    /// that work.
    func conversationEnded(_ pane: UUID) {
        setClaims([], of: pane)
        RecapTitles.shared.forget(pane)
    }

    private func setClaims(_ claims: [String], of pane: UUID) {
        guard (featureClaims[pane] ?? []) != claims else { return }
        featureClaims[pane] = claims.isEmpty ? nil : claims
        zoneStore.writeClaims(pane, claims)
        writeZoneFiles()
        for card in cards where card.surfaceTree.contains(where: { $0.id == pane }) { card.applyTitleToWindow() }
    }

    /// Pane `pane`'s Claude's name, else its card's title.
    func agentTitle(_ pane: UUID) -> String? {
        agentName(of: pane) ?? cards.first { $0.surfaceTree.contains { $0.id == pane } }?.title
    }

    /// One delivery attempt `delay` from now, never inside the caller's
    /// turn: a delivery's own `setTickets` asks for the next. A later call
    /// replaces one still waiting.
    func deliverSoon(after delay: TimeInterval = 0) {
        deliveryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.deliverReadyTickets() } }
        deliveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// For each feature, the ticket that may start (TicketQueue.next) goes
    /// to the first of its panes, in card order and not the project's
    /// manager, whose Claude is off and whose screen shows an empty input
    /// box. It's typed first and marked working only once typing took, in
    /// this one turn; with nothing typed it stays queued and Lostty looks
    /// again.
    func deliverReadyTickets() {
        deliveryWork = nil
        startedByHand = startedByHand.filter { key in tickets.contains { $0.key == key && $0.state == .queued } }
        let panes = cards.flatMap { Array($0.surfaceTree) }
        var next = tickets
        var waiting = false
        let pid = ProcessInfo.processInfo.processIdentifier
        for domain in model.zones {
            guard let parent = domain.parent, let project = model.zone(parent),
                  let ticket = TicketQueue.next(
                    in: domain.id, of: orcaReleased(next), autoStart: project.autoStart == true, startedByHand: startedByHand),
                  let key = ticket.key else { continue }
            let featurePanes = panes.filter { membership.panes.zones[$0.id] == domain.id && $0.id != project.manager }
            let agent = featurePanes.first { pane in
                ClaudeRuntime.shared.phase(pane.id).isOff
                    && TicketDelivery.input(in: TicketDelivery.screen(
                        of: pane, session: TmuxOwnership.showing(pane.id, ownedBy: pid, in: tmuxSessions).first?.id)) == .empty
            }
            // With none free, a sleeping one wakes for it.
            if agent == nil, let sleeper = featurePanes.first(where: { PaneSleep.shared.phase($0.id) != nil }) {
                PaneSleep.shared.wake(sleeper.id)
            }
            guard let agent, let delivered = TicketQueue.delivering(key, into: agent.id, in: next),
                  orcaStartTicket(ticket, feature: domain.name, into: agent) else {
                waiting = true
                continue
            }
            next = delivered
            startedByHand.remove(key)
        }
        setTickets(next)
        if deliverNews() { waiting = true }
        if waiting, deliveryWork == nil { deliverSoon(after: Self.deliveryRetry) }
    }
}
#endif
