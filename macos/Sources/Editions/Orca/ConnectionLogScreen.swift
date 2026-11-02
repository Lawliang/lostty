#if os(iOS)
import LosttyRemote
import SwiftUI

/// Orca edition: the phone's last connection events, kept on the phone.
@MainActor
final class ConnectionLogStore: ObservableObject {
    static let shared = ConnectionLogStore()
    static let key = "LosttyOrcaConnectionLog"

    @Published private(set) var log: ConnectionLog
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = ConnectionLog.load(defaults.data(forKey: Self.key))
    }

    /// Every attempt to reach the Mac lands here, from any task.
    func start() {
        RemoteConnection.onAttempt = { event in
            Task { @MainActor in ConnectionLogStore.shared.record(event) }
        }
    }

    func record(_ event: ConnectionEvent) {
        log.record(event)
        defaults.set(log.data(), forKey: Self.key)
    }

    func clear() {
        log.clear()
        defaults.set(log.data(), forKey: Self.key)
    }
}

/// Settings → Connection Log: what happened when the phone tried to reach
/// the Mac, newest first, and a button that tries now.
struct ConnectionLogScreen: View {
    @EnvironmentObject private var store: MobileStore
    @ObservedObject private var logs = ConnectionLogStore.shared
    @State private var testing = false

    var body: some View {
        List {
            Section {
                Button {
                    test()
                } label: {
                    HStack {
                        Text(testing ? "Testing…" : "Test Connection")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing || store.settings.remoteHosts.isEmpty)
            } footer: {
                Text("Reaches your Mac over Tailscale and lists its terminals, as the Terminals tab does.")
            }
            Section("Last \(ConnectionLog.limit) Events") {
                if logs.log.events.isEmpty {
                    Text("Nothing yet.").foregroundStyle(LosttyTheme.textSecondary)
                }
                ForEach(logs.log.events) { event in EventRow(event: event) }
            }
        }
        .scrollContentBackground(.hidden)
        .losttyScreen()
        .navigationTitle("Connection Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Clear") { logs.clear() }.disabled(logs.log.events.isEmpty)
        }
    }

    private func test() {
        testing = true
        Task {
            let started = Date()
            do {
                let count = try await store.withConnection { try await $0.sessions().count }
                let seconds = Date().timeIntervalSince(started)
                logs.record(ConnectionEvent(
                    date: Date(), kind: .testPassed, host: "",
                    detail: "\(count) terminal\(count == 1 ? "" : "s") listed in \(String(format: "%.1f", seconds)) s"))
            } catch {
                logs.record(ConnectionEvent(
                    date: Date(), kind: .testFailed, host: "",
                    detail: (error as? RemoteError)?.message ?? error.localizedDescription))
            }
            testing = false
        }
    }
}

private struct EventRow: View {
    let event: ConnectionEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: event.kind.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(event.kind.isProblem ? LosttyTheme.warning : LosttyTheme.success)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(LosttyFont.bodyEmphasis).foregroundStyle(LosttyTheme.textPrimary)
                    Spacer(minLength: 8)
                    Text(event.date, format: .dateTime.hour().minute().second())
                        .font(LosttyFont.detail)
                        .monospacedDigit()
                        .foregroundStyle(LosttyTheme.textSecondary)
                }
                if !event.host.isEmpty {
                    Text(event.host).font(LosttyFont.mono(.footnote, size: 13)).foregroundStyle(LosttyTheme.textSecondary)
                }
                if let detail = event.detail {
                    Text(detail).font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch event.kind {
        case .connected: "Connected"
        case .failed: "Couldn't connect"
        case .dropped: "Connection dropped"
        case .testPassed: "Test passed"
        case .testFailed: "Test failed"
        }
    }
}
#endif
