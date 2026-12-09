#if os(macOS)
import Foundation

/// How work and news move between the owner, a project's manager and its
/// feature agents in the Orca edition: what agents are told, and the pure
/// rules the canvas applies (`CanvasController+OrcaHarness`).
enum OrcaHarness {
    /// Where the edition keeps its own data; Core's files stay untouched.
    static let dataFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Lostty/editions/orca")

    /// Off, Lostty types no news; the lines wait. The edition's switch for
    /// typing news into agents, on unless set.
    static let typesNewsKey = "LosttyOrcaTypesNews"
    static var typesNews: Bool { UserDefaults.standard.object(forKey: typesNewsKey) as? Bool ?? true }

    static let workerRules = """
        Use blocked, not review, if it isn't done. Never hide a failure in the note. \
        Don't start other work; Lostty types your next ticket. \
        Ask the owner in this terminal, never with a question-prompt tool. \
        A direct request from the owner still comes first.
        """

    /// One paragraph in every zone agent's brief: which way work goes.
    static let tierMap = """
        To tell another agent something, use SendMessage. To hand off work with nothing coming back, \
        use the lostty-open-terminal skill. For work that must come back, ask the owner or the \
        project's manager to put it on the board as a ticket. To show the owner a chart, table or diagram, \
        write it as an HTML file and run `lostty +visual <file>`: it opens in a card beside you. \
        Iterating on the same thing, rewrite that file and run it again: its tab reloads. A new topic \
        gets a new file, which opens as a new tab in the same card. \
        When you start work, name its kind with `lostty +job "<Feature|Refactor|Bug fix|Performance|Explore>"`: \
        it shows on your terminal's row.
        """

    static let managerNews = "Lostty types news here when tickets move. Don't poll; end your turn."

    /// What a feature's agent is typed: Core's ticket, then the rules.
    static func prompt(for ticket: CanvasTicket, feature: String) -> String {
        TicketDelivery.prompt(for: ticket, feature: feature) + "\n\n" + workerRules
    }

    /// A manager's brief, with how its news reaches it.
    static func managerBrief(_ brief: String) -> String {
        brief + "\n" + managerNews
    }

    /// `Lostty: TB-8 · Login is blocked. Run lostty +ticket show TB-8.`:
    /// short, with nothing a worker wrote, which `+ticket show` prints.
    static func newsLine(_ key: String, feature: String, state: CanvasTicket.State) -> String {
        let moved = switch state {
        case .review: "is ready for review"
        case .blocked: "is blocked"
        default: "is \(state.title.lowercased())"
        }
        return "Lostty: \(key) · \(feature) \(moved). Run `lostty +ticket show \(key)`."
    }
}

extension CanvasModel {
    /// Pane `pane`'s zone file, in zone `zone`, with the tier map, and for
    /// its project's manager how news reaches it.
    func orcaZoneFile(_ file: CanvasZoneFile, pane: UUID, zone id: UUID) -> CanvasZoneFile {
        let isManager = projectZone(id).flatMap { zone($0)?.manager } == pane
        return CanvasZoneFile(
            start: [file.start, isManager ? OrcaHarness.managerNews : nil, OrcaHarness.tierMap].compactMap { $0 }
                .joined(separator: "\n"),
            zone: file.zone, folder: file.folder, members: file.members, features: file.features, board: file.board,
            claim: file.claim)
    }

    /// The news each project's manager gets of the tickets that moved to
    /// review or blocked between `old` and `new`, while it sits inside its
    /// project as `panes` has it.
    func orcaManagerNews(
        from old: [CanvasTicket], to new: [CanvasTicket], panes: CanvasPaneZones
    ) -> [(manager: UUID, line: String)] {
        new.compactMap { ticket in
            guard [.review, .blocked].contains(ticket.state), let key = ticket.key,
                  old.first(where: { $0.key == key })?.state != ticket.state,
                  let id = ticket.zone, let feature = zone(id), let project = projectZone(id),
                  let manager = zone(project)?.manager,
                  panes.zones[manager].flatMap(projectZone) == project else { return nil }
            return (manager, OrcaHarness.newsLine(key, feature: feature.name, state: ticket.state))
        }
    }
}

/// Why Lostty didn't take a `lostty +ticket` report, told back to the pane
/// that sent it, since the CLI can't hear back.
enum OrcaTicketRefusal: Equatable {
    /// The pane is neither a feature's agent nor its project's manager.
    case notOnBoard
    case noTicket(key: String)
    case otherFeature(key: String, feature: String)
    case notWorking(key: String, state: CanvasTicket.State)
    /// The manager reported review or blocked, which is the agent's to do.
    case managerReports(key: String)
    /// Someone other than the project's manager added or assigned.
    case managerOnly
    case noFeature(name: String, project: String)
    case notQueued(key: String, state: CanvasTicket.State)

    /// Why `report` from a pane acting as `actor` changes nothing; nil when
    /// it applies, or repeats what the board already says.
    static func of(
        _ report: TicketReport, from actor: TicketActor?, tickets: [CanvasTicket], in model: CanvasModel
    ) -> OrcaTicketRefusal? {
        switch report {
        case .working:
            return nil
        case .review(let key, _), .blocked(let key, _):
            let wanted: CanvasTicket.State = if case .review = report { .review } else { .blocked }
            guard let actor else { return .notOnBoard }
            guard case .agent(let domain) = actor else {
                return if case .manager = actor { .managerReports(key: key) } else { .notOnBoard }
            }
            guard let ticket = tickets.first(where: { $0.key == key }) else { return .noTicket(key: key) }
            guard ticket.zone == domain else {
                return .otherFeature(key: key, feature: ticket.zone.flatMap { model.zone($0)?.name } ?? "To assign")
            }
            guard ticket.state != wanted else { return nil }
            return ticket.state == .working ? nil : .notWorking(key: key, state: ticket.state)
        case .add:
            guard case .manager = actor else { return .managerOnly }
            return nil
        case .assign(let key, let name):
            guard case .manager(let project) = actor else { return .managerOnly }
            guard let ticket = tickets.first(where: { $0.key == key }),
                  ticket.zone.flatMap(model.projectZone) == project else { return .noTicket(key: key) }
            guard model.feature(named: name, in: project) != nil else {
                return .noFeature(name: name, project: model.zone(project)?.name ?? "")
            }
            return ticket.state == .queued ? nil : .notQueued(key: key, state: ticket.state)
        }
    }

    /// The news line: what happened and what to do instead.
    var line: String {
        let why = switch self {
        case .notOnBoard:
            "this terminal isn't a feature's agent or its project's manager. "
                + "Ask the owner to move its card into the feature's zone."
        case .noTicket(let key):
            "there's no ticket \(key) in this project. Run `lostty +ticket list`."
        case .otherFeature(let key, let feature):
            "\(key) belongs to \(feature), not this terminal's feature. Report only the ticket Lostty typed here."
        case .notWorking(let key, let state):
            "\(key) is \(state.title.lowercased()), not working, so it can't move. Run `lostty +ticket show \(key)`."
        case .managerReports(let key):
            "the manager doesn't move tickets; \(key)'s feature agent reports review or blocked."
        case .managerOnly:
            "only the project's manager adds or assigns tickets. Ask the owner or the manager."
        case .noFeature(let name, let project):
            "there's no feature named \(name) in \(project). Run `lostty +ticket list` for the features."
        case .notQueued(let key, let state):
            "\(key) is \(state.title.lowercased()); only a queued ticket moves to another feature."
        }
        return "Lostty: your last `lostty +ticket` report didn't count: " + why
    }
}

extension TicketQueue {
    /// Ticket `key`, working in `pane`, back at the front of its feature's
    /// queue: typing it in didn't start a turn. nil when it has moved since.
    static func requeueing(_ key: String, from pane: UUID, in tickets: [CanvasTicket]) -> [CanvasTicket]? {
        guard let index = tickets.firstIndex(where: { $0.key == key }) else { return nil }
        var ticket = tickets[index]
        guard ticket.state == .working, ticket.agentPane == pane,
              ticket.move(to: .queued, note: ticket.note, by: .owner) else { return nil }
        var result = tickets
        result.remove(at: index)
        let front = result.firstIndex { $0.zone == ticket.zone && $0.state == .queued } ?? index
        result.insert(ticket, at: front)
        return result
    }
}

/// `editions/orca/panes/<PANE>.tickets.json`: the tickets of a pane's
/// project, as `lostty +ticket show <key>` prints one.
struct OrcaTicketFile: Codable, Equatable {
    struct Ticket: Codable, Equatable {
        let key: String
        /// Its feature's name, or "To assign".
        let feature: String
        let state: String
        let summary: String
        let details: String
        /// The last review or blocked line, or the owner's Send back note.
        let note: String?
    }

    let tickets: [Ticket]
}

extension CanvasModel {
    /// Project `project`'s created tickets, for its panes' ticket files.
    func orcaTicketFile(_ project: UUID, tickets: [CanvasTicket]) -> OrcaTicketFile {
        OrcaTicketFile(tickets: tickets.compactMap { ticket in
            guard let key = ticket.key, ticket.zone.flatMap(projectZone) == project else { return nil }
            let feature = ticket.zone.flatMap { $0 == project ? nil : zone($0)?.name } ?? "To assign"
            return OrcaTicketFile.Ticket(
                key: key, feature: feature, state: ticket.state.rawValue, summary: ticket.summary,
                details: ticket.details, note: ticket.note)
        })
    }
}
#endif
