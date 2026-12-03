#if os(macOS)
import AppKit
import SwiftUI

/// What the Orca edition adds to a ticket's row: an orange chip when its
/// agent stopped without reporting, "after TB-6" while it waits for
/// another ticket, and its repeat.
struct OrcaTicketBadges: View {
    static let stoppedColor = NSColor(Color(light: 0xEE6A33, dark: 0xFF8A4C))

    @ObservedObject var board: TicketBoard
    let ticket: CanvasTicket
    @ObservedObject private var stops = OrcaSilentStops.shared
    @ObservedObject private var store = OrcaBoardStore.shared

    var body: some View {
        HStack(spacing: 6) {
            if let key = ticket.key, ticket.state == .working, stops.byPane.values.contains(key) {
                Text("Stopped · no report")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: Self.stoppedColor))
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Color(nsColor: Self.stoppedColor).opacity(0.14), in: Capsule())
                    .help("Its agent ended its turn without lostty +ticket review or blocked. Its manager was told.")
            }
            if let dependency = waitingFor {
                Text("after \(dependency.key ?? "")")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help(hoverLine(dependency))
            }
            if let key = ticket.key, let schedule = store.schedule(of: key) {
                Label(OrcaRepeatText.short(schedule.every), systemImage: "repeat")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("Repeats \(OrcaRepeatText.short(schedule.every).lowercased()). Next "
                        + schedule.nextRun.formatted(date: .abbreviated, time: .shortened) + ".")
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// The ticket this one waits for, while it's queued and that isn't done.
    private var waitingFor: CanvasTicket? {
        guard let key = ticket.key, OrcaAfter.held(board.list.tickets, after: store.after).contains(key),
              let dependency = store.after[key] else { return nil }
        return board.list.tickets.first { $0.key == dependency }
    }

    /// `Waits for TB-6 · Payments: Add checkout (Working)`, across features.
    private func hoverLine(_ dependency: CanvasTicket) -> String {
        let feature = dependency.zone.flatMap { board.canvas?.model.zone($0)?.name } ?? "To assign"
        return "Waits for \(dependency.key ?? "") · \(feature): \(dependency.summary) (\(dependency.state.title))"
    }
}

/// A ticket's Repeat row in the inspector: a preset, its time, and an
/// optional shell precheck. Each run adds a copy of the ticket to its
/// zone's board.
struct OrcaRepeatRow: View {
    @ObservedObject var board: TicketBoard
    let ticket: CanvasTicket
    @ObservedObject private var store = OrcaBoardStore.shared
    @State private var precheck = ""

    private var key: String { ticket.key ?? "" }
    private var schedule: OrcaSchedule? { store.schedule(of: key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Repeat")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                Picker("Repeat", selection: kind) {
                    Text("Never").tag(OrcaRepeat.Kind?.none)
                    ForEach(OrcaRepeat.Kind.allCases, id: \.self) { kind in
                        Text(OrcaRepeatText.title(kind)).tag(OrcaRepeat.Kind?.some(kind))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .disabled(ticket.zone == nil)
                if let every = schedule?.every {
                    if every.kind == .weekly {
                        Picker("Day", selection: field(\.weekday)) {
                            ForEach(1...7, id: \.self) { day in Text(Calendar.current.weekdaySymbols[day - 1]).tag(day) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                    }
                    if every.kind == .hourly {
                        Picker("Minute", selection: field(\.minute)) {
                            ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { Text(":\(String(format: "%02d", $0))").tag($0) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                    } else {
                        DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 30)
            if ticket.zone == nil {
                note("Put the ticket in a feature to repeat it.")
            } else if schedule != nil {
                TextField("Precheck command (optional): a run is skipped when it fails", text: $precheck)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .controlSize(.small)
                    .onSubmit { board.canvas?.orcaSetRepeat(schedule?.every, precheck: precheck, on: key) }
                    .padding(.horizontal, 6)
                note(OrcaScheduler.isOn
                    ? "Each run adds a copy of this ticket to its feature, typed in when the agent is free."
                    : "Scheduled tickets are off in the board's settings, so none are added.")
            }
        }
        .onAppear { precheck = schedule?.precheck ?? "" }
    }

    private var kind: Binding<OrcaRepeat.Kind?> {
        Binding(
            get: { schedule?.every.kind },
            set: { kind in
                var every = schedule?.every ?? OrcaRepeat(kind: .daily)
                if let kind { every.kind = kind }
                board.canvas?.orcaSetRepeat(kind == nil ? nil : every, on: key)
            })
    }

    private func field(_ path: WritableKeyPath<OrcaRepeat, Int>) -> Binding<Int> {
        Binding(
            get: { schedule?.every[keyPath: path] ?? 0 },
            set: { value in
                guard var every = schedule?.every else { return }
                every[keyPath: path] = value
                board.canvas?.orcaSetRepeat(every, on: key)
            })
    }

    private var time: Binding<Date> {
        Binding(
            get: {
                let every = schedule?.every ?? OrcaRepeat(kind: .daily)
                return Calendar.current.date(bySettingHour: every.hour, minute: every.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                guard var every = schedule?.every else { return }
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                every.hour = parts.hour ?? every.hour
                every.minute = parts.minute ?? every.minute
                board.canvas?.orcaSetRepeat(every, on: key)
            })
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
    }
}

/// The board settings' switch for scheduled tickets.
struct OrcaScheduledTicketsSwitch: View {
    @AppStorage(OrcaScheduler.enabledKey) private var isOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Scheduled tickets")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Toggle("Add repeating tickets on schedule", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
            Text(isOn
                ? "A ticket with a Repeat comes back on its schedule and is typed into its feature's agent. "
                    + "Nothing repeats until you set a Repeat on a ticket."
                : "No repeating ticket is added. When you turn this on, a run missed in the last 12 hours runs once.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum OrcaRepeatText {
    static func title(_ kind: OrcaRepeat.Kind) -> String {
        switch kind {
        case .hourly: "Hourly"
        case .daily: "Daily"
        case .weekdays: "Weekdays"
        case .weekly: "Weekly"
        }
    }

    /// "Daily 9:00", "Hourly at :15", "Weekly Mon 9:00".
    static func short(_ every: OrcaRepeat) -> String {
        let time = String(format: "%d:%02d", every.hour, every.minute)
        switch every.kind {
        case .hourly: return String(format: "Hourly at :%02d", every.minute)
        case .daily: return "Daily \(time)"
        case .weekdays: return "Weekdays \(time)"
        case .weekly:
            let day = Calendar.current.shortWeekdaySymbols[(every.weekday - 1).clamped(to: 0...6)]
            return "Weekly \(day) \(time)"
        }
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
#endif
