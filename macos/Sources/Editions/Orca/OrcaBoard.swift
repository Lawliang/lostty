#if os(macOS)
import Combine
import Foundation

/// The Orca edition's board data, apart from Core's saved board, keyed by
/// ticket key: which ticket waits for which (`--after`), and the repeating
/// tickets. Saved in `editions/orca/board.json`.
@MainActor
final class OrcaBoardStore: ObservableObject {
    static let shared = OrcaBoardStore(file: OrcaHarness.dataFolder.appendingPathComponent("board.json"))

    struct File: Codable, Equatable {
        /// Ticket key → the key of the ticket it waits for.
        var after: [String: String] = [:]
        var schedules: [OrcaSchedule] = []

        init(after: [String: String] = [:], schedules: [OrcaSchedule] = []) {
            self.after = after
            self.schedules = schedules
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            after = (try? c.decodeIfPresent([String: String].self, forKey: .after)) ?? [:]
            schedules = (try? c.decodeIfPresent([OrcaSchedule].self, forKey: .schedules)) ?? []
        }
    }

    let file: URL
    @Published private(set) var data: File

    init(file: URL) {
        self.file = file
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        data = (try? Data(contentsOf: file)).flatMap { try? decoder.decode(File.self, from: $0) } ?? File()
    }

    var after: [String: String] { data.after }
    var schedules: [OrcaSchedule] { data.schedules }

    func setAfter(_ key: String, waitsFor dependency: String?) {
        change { $0.after[key] = dependency }
    }

    /// The schedule ticket `key` was made by or set on.
    func schedule(of key: String) -> OrcaSchedule? {
        data.schedules.first { $0.source == key || $0.lastTicket == key }
    }

    /// `schedule` in place of the one with its id, or added.
    func put(_ schedule: OrcaSchedule) {
        change { file in
            if let index = file.schedules.firstIndex(where: { $0.id == schedule.id }) {
                file.schedules[index] = schedule
            } else {
                file.schedules.append(schedule)
            }
        }
    }

    func remove(_ id: UUID) {
        change { $0.schedules.removeAll { $0.id == id } }
    }

    /// Links whose ticket is no longer on the board go.
    func prune(keeping tickets: [CanvasTicket]) {
        let keys = Set(tickets.compactMap(\.key))
        guard data.after.keys.contains(where: { !keys.contains($0) }) else { return }
        change { $0.after = $0.after.filter { keys.contains($0.key) } }
    }

    private func change(_ edit: (inout File) -> Void) {
        var next = data
        edit(&next)
        guard next != data else { return }
        data = next
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let bytes = try? encoder.encode(next) else { return }
        try? bytes.write(to: file, options: .atomic)
    }
}

/// `lostty +ticket add … --after TB-6`: the one link of Orca's task graph
/// Lostty keeps. A queued ticket waits while the ticket it's after is on
/// the board and not done.
enum OrcaAfter {
    /// The report's JSON without a trailing `"--after", key` an add
    /// carries, and that key; the JSON as it is for anything else.
    static func split(_ json: String) -> (json: String, after: String?) {
        guard var words = try? JSONDecoder().decode([String].self, from: Data(json.utf8)),
              words.count >= 3, words.first == "add", words[words.count - 2] == "--after" else { return (json, nil) }
        let key = words.removeLast().trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        words.removeLast()
        guard let data = try? JSONEncoder().encode(words), let core = String(bytes: data, encoding: .utf8) else {
            return (json, nil)
        }
        return (core, key.isEmpty ? nil : key)
    }

    /// The keys of queued tickets still waiting for the one they're after.
    static func held(_ tickets: [CanvasTicket], after: [String: String]) -> Set<String> {
        let states = Dictionary(tickets.compactMap { t in t.key.map { ($0, t.state) } }, uniquingKeysWith: { a, _ in a })
        return Set(tickets.compactMap { ticket in
            guard ticket.state == .queued, let key = ticket.key, let dependency = after[key],
                  let state = states[dependency], state != .done else { return nil }
            return key
        })
    }

    /// `tickets` without those held, for TicketQueue.next to pick from.
    static func released(_ tickets: [CanvasTicket], after: [String: String]) -> [CanvasTicket] {
        let held = held(tickets, after: after)
        return held.isEmpty ? tickets : tickets.filter { !held.contains($0.key ?? "") }
    }
}

/// When a repeating ticket comes back: one of Orca's presets, in local
/// time. `hour` is unused by hourly, `weekday` (1 Sunday … 7 Saturday)
/// by all but weekly.
struct OrcaRepeat: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case hourly, daily, weekdays, weekly
    }

    var kind: Kind
    var hour = 9
    var minute = 0
    var weekday = 2

    /// The latest slot at or before `now`.
    func latest(atOrBefore now: Date, calendar: Calendar) -> Date {
        var slot = step(from: now.addingTimeInterval(1), direction: .backward, calendar: calendar)
        if slot > now { slot = step(from: slot, direction: .backward, calendar: calendar) }
        return slot
    }

    /// The first slot after `date`.
    func next(after date: Date, calendar: Calendar) -> Date {
        step(from: date, direction: .forward, calendar: calendar)
    }

    private func step(from date: Date, direction: Calendar.SearchDirection, calendar: Calendar) -> Date {
        var components = DateComponents(minute: minute, second: 0)
        if kind != .hourly { components.hour = hour }
        if kind == .weekly { components.weekday = weekday }
        var slot = date
        repeat {
            slot = calendar.nextDate(
                after: slot, matching: components, matchingPolicy: .nextTime, direction: direction) ?? slot
        } while kind == .weekdays && calendar.isDateInWeekend(slot)
        return slot
    }
}

/// A repeating ticket: at each slot Lostty adds a copy of `template` to
/// its zone's board, and auto-start delivers it when the feature's agent
/// is free.
struct OrcaSchedule: Codable, Equatable, Identifiable {
    var id = UUID()
    /// The ticket the repeat was set on.
    var source: String
    var every: OrcaRepeat
    /// A shell command run in the zone's folder before each run; a
    /// nonzero exit skips the run. Empty for none.
    var precheck = ""
    /// What each run copies: summary, details, type, priority and zone.
    var template: CanvasTicket
    /// No slot before this fires.
    var nextRun: Date
    /// The slot that last fired or was skipped: at most one run per slot.
    var lastSlot: Date?
    /// The ticket the last run added.
    var lastTicket: String?
}

/// What a schedule does at a tick.
enum OrcaScheduleStep: Equatable {
    case wait
    case fire(slot: Date)
    /// The slot is older than the grace: skipped, with no backfill.
    case missed(slot: Date)
}

/// Orca's automation clock: a 60 s tick, one run at launch, at most one
/// catch-up within 12 hours of its slot, no backfill, one run per slot.
enum OrcaScheduleClock {
    static let tick: TimeInterval = 60
    static let grace: TimeInterval = 12 * 3600

    /// What `schedule` does at `now`, and the schedule after it.
    static func step(_ schedule: OrcaSchedule, now: Date, calendar: Calendar) -> (OrcaScheduleStep, OrcaSchedule) {
        guard now >= schedule.nextRun else { return (.wait, schedule) }
        var next = schedule
        next.nextRun = schedule.every.next(after: now, calendar: calendar)
        let slot = schedule.every.latest(atOrBefore: now, calendar: calendar)
        if let last = schedule.lastSlot, slot <= last { return (.wait, next) }
        next.lastSlot = slot
        let late = now.timeIntervalSince(slot) > grace + 2 * tick
        return (late ? .missed(slot: slot) : .fire(slot: slot), next)
    }

    /// A new repeat on `ticket` from `now`: its first run is the next slot,
    /// since the ticket itself is this one's.
    static func schedule(
        _ every: OrcaRepeat, on ticket: CanvasTicket, now: Date, calendar: Calendar, keeping old: OrcaSchedule? = nil
    ) -> OrcaSchedule {
        var schedule = old ?? OrcaSchedule(
            source: ticket.key ?? "", every: every, template: ticket, nextRun: now)
        if old?.every != every { schedule.nextRun = every.next(after: now, calendar: calendar) }
        schedule.every = every
        schedule.template = ticket
        return schedule
    }
}

/// Runs schedules each tick: a slot due adds its ticket unless the
/// switch is off, its zone is gone, its last run is still queued or
/// working, or its precheck fails.
@MainActor
final class OrcaScheduler {
    /// The switch for adding scheduled tickets, which type into agents;
    /// on unless set, though nothing runs until the owner makes a repeat.
    nonisolated static let enabledKey = "LosttyOrcaScheduledTickets"
    nonisolated static var isOn: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    typealias Precheck = (_ command: String, _ folder: String?) async -> Bool

    let store: OrcaBoardStore
    let now: () -> Date
    let calendar: Calendar
    let precheck: Precheck
    let isOn: () -> Bool
    private var ticking = false

    init(
        store: OrcaBoardStore, now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
        precheck: @escaping Precheck = OrcaPrecheck.run, isOn: @escaping () -> Bool = { OrcaScheduler.isOn }
    ) {
        self.store = store
        self.now = now
        self.calendar = calendar
        self.precheck = precheck
        self.isOn = isOn
    }

    /// One tick. `tickets` gives the board now, `zone` whether a zone is
    /// still there and its folder, and `add` puts a run's ticket on the
    /// board and returns its key.
    func tick(
        tickets: () -> [CanvasTicket], zone: (UUID) -> (exists: Bool, folder: String?),
        add: (CanvasTicket) -> String?
    ) async {
        guard isOn(), !ticking else { return }
        ticking = true
        defer { ticking = false }
        for schedule in store.schedules {
            let (step, next) = OrcaScheduleClock.step(schedule, now: now(), calendar: calendar)
            store.put(next)
            guard case .fire = step, let home = next.template.zone, zone(home).exists else { continue }
            let board = tickets()
            if let last = next.lastTicket, let ticket = board.first(where: { $0.key == last }),
               [.queued, .working].contains(ticket.state) { continue }
            if !next.precheck.trimmingCharacters(in: .whitespaces).isEmpty {
                guard await precheck(next.precheck, zone(home).folder), isOn() else { continue }
            }
            guard let current = store.schedules.first(where: { $0.id == next.id }) else { continue }
            let template = tickets().first { $0.key == current.source } ?? current.template
            let run = CanvasTicket(
                summary: template.summary, kind: template.kind, priority: template.priority,
                details: template.details, zone: template.zone ?? home)
            guard let key = add(run) else { continue }
            var fired = current
            fired.lastTicket = key
            if template.key == current.source { fired.template = template }
            store.put(fired)
        }
    }
}

/// An optional shell precheck: `/bin/sh -c` in the zone's folder, passing
/// when it exits 0 within its time.
enum OrcaPrecheck {
    static let timeout: TimeInterval = 60

    static func run(_ command: String, in folder: String?) async -> Bool {
        await run(command, in: folder, timeout: timeout)
    }

    static func run(_ command: String, in folder: String?, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { done in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let once = OrcaOnce()
            process.terminationHandler = { finished in
                once.run { done.resume(returning: finished.terminationStatus == 0) }
            }
            do {
                try process.run()
            } catch {
                once.run { done.resume(returning: false) }
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.run {
                    process.terminate()
                    done.resume(returning: false)
                }
            }
        }
    }
}

/// Runs its first call's work only.
private final class OrcaOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var ran = false

    func run(_ work: () -> Void) {
        lock.lock()
        let first = !ran
        ran = true
        lock.unlock()
        if first { work() }
    }
}
#endif
