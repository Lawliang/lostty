#if os(macOS)
import AppKit

/// The Orca edition's harness on the canvas: tickets and news typed through
/// `OrcaTypist`, managers woken with news, refused reports told back, and
/// the ticket files `lostty +ticket show` reads. Core's board calls in here.
///
/// For later work such as noticing a silent stop (a working ticket whose
/// pane went idle without a report): `orcaTicket(workingIn:)` maps a pane
/// to its ticket, `TicketQueue.working(tickets)` maps all of them, and
/// `orcaTellManager(of:_:)` or `orcaTell(_:_:)` queue a news line.
extension CanvasController {
    /// Starts typing `ticket` into `view`, the agent of `feature`; false,
    /// with nothing typed, when the pane can't take it now. A ticket whose
    /// typing doesn't start a turn goes back to the front of its queue.
    func orcaStartTicket(_ ticket: CanvasTicket, feature: String, into view: Ghostty.SurfaceView) -> Bool {
        guard let key = ticket.key,
              let typing = OrcaTypist.shared.start(OrcaHarness.prompt(for: ticket, feature: feature), into: orcaPane(view))
        else { return false }
        let pane = view.id
        Task { @MainActor [weak self] in
            let outcome = await typing.value
            guard let self, outcome != .sent,
                  let requeued = TicketQueue.requeueing(key, from: pane, in: tickets) else { return }
            startedByHand.insert(key)
            setTickets(requeued)
        }
        return true
    }

    /// Types each pane's waiting news when its Claude is free. True while
    /// some wait, so Lostty looks again.
    func deliverNews() -> Bool {
        let news = OrcaNews.shared
        guard OrcaHarness.typesNews, !news.lines.isEmpty else { return false }
        let views = cards.flatMap { Array($0.surfaceTree) }
        for (id, lines) in news.lines {
            guard let view = views.first(where: { $0.id == id }),
                  let typing = OrcaTypist.shared.start(lines.joined(separator: "\n"), into: orcaPane(view)) else { continue }
            Task { @MainActor [weak self] in
                if await typing.value == .sent { news.delivered(lines, to: id) }
                self?.deliverSoon()
            }
        }
        return true
    }

    /// Queues `line` for pane `pane`, typed when its Claude is free.
    func orcaTell(_ pane: UUID, _ line: String) {
        OrcaNews.shared.tell(pane, line)
        deliverSoon()
    }

    /// Queues `line` for the manager of `ticket`'s project, while it sits
    /// inside the project; false when there's none.
    @discardableResult
    func orcaTellManager(of ticket: CanvasTicket, _ line: String) -> Bool {
        guard let project = ticket.zone.flatMap(model.projectZone), let manager = model.zone(project)?.manager,
              membership.panes.zones[manager].flatMap(model.projectZone) == project else { return false }
        orcaTell(manager, line)
        return true
    }

    /// The ticket working in pane `pane`, the one Lostty typed there.
    func orcaTicket(workingIn pane: UUID) -> CanvasTicket? {
        TicketQueue.working(tickets)[pane].flatMap { key in tickets.first { $0.key == key } }
    }

    /// The managers hear of tickets moving to review or blocked.
    func orcaTellManagers(from old: [CanvasTicket], to new: [CanvasTicket]) {
        for news in model.orcaManagerNews(from: old, to: new, panes: membership.panes) {
            OrcaNews.shared.tell(news.manager, news.line)
        }
    }

    /// A report Lostty didn't take: its pane hears why, unless it only
    /// repeats what the board says.
    func orcaReportRefused(_ report: TicketReport, actor: TicketActor?, from pane: UUID) {
        guard let refusal = OrcaTicketRefusal.of(report, from: actor, tickets: tickets, in: model) else { return }
        orcaTell(pane, refusal.line)
    }

    /// Each pane in a project zone has its project's ticket file.
    func writeOrcaTicketFiles() {
        var files: [UUID: OrcaTicketFile] = [:]
        for (pane, zone) in membership.panes.zones {
            guard let project = model.projectZone(zone) else { continue }
            files[pane] = model.orcaTicketFile(project, tickets: tickets)
        }
        OrcaTicketFiles.shared.write(files)
    }

    func orcaPane(_ view: Ghostty.SurfaceView) -> OrcaSurfacePane {
        let pid = ProcessInfo.processInfo.processIdentifier
        return OrcaSurfacePane(view, session: TmuxOwnership.showing(view.id, ownedBy: pid, in: tmuxSessions).first?.id)
    }
}

/// The ticket files in `editions/orca/panes`, written when they change; a
/// pane no longer in a project zone loses its file.
@MainActor
final class OrcaTicketFiles {
    static let shared = OrcaTicketFiles(folder: OrcaHarness.dataFolder.appendingPathComponent("panes"))

    let folder: URL
    private var written: [UUID: OrcaTicketFile] = [:]

    init(folder: URL) {
        self.folder = folder
    }

    func url(_ pane: UUID) -> URL {
        folder.appendingPathComponent("\(pane.uuidString).tickets.json")
    }

    func write(_ files: [UUID: OrcaTicketFile]) {
        for pane in written.keys where files[pane] == nil {
            try? FileManager.default.removeItem(at: url(pane))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        for (pane, file) in files where written[pane] != file {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let data = try? encoder.encode(file) else { continue }
            try? data.write(to: url(pane), options: .atomic)
        }
        written = files
    }

    /// The files of panes not in `live` go: a quit or a crash left them.
    func sweep(keeping live: Set<UUID>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".tickets.json") {
            guard let pane = UUID(uuidString: String(name.prefix(36))), !live.contains(pane) else { continue }
            try? FileManager.default.removeItem(at: url(pane))
        }
    }
}
#endif
