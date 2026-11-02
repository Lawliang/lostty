#if os(macOS)
import AppKit
import CoreGraphics
import LosttyRemote
import SwiftUI

/// Orca edition on the Mac: pushes the phone's waiting notes through
/// Apple's push service, by `PushLedger`'s rules, once the owner has given
/// it an APNs key. Until then it reviews the same way and keeps what it
/// would have sent, so Set Up Push shows it working. Its files, all in
/// `editions/orca/`: `push.json` (the rules), `push/apns.json` (the key's
/// ID, team and path), `push/phones/` (tokens the phones left),
/// `push/ledger.json` (what went out) and `push/status.json` (what's
/// missing, for the phone).
@MainActor
final class OrcaPushKeeper: ObservableObject {
    static let shared = OrcaPushKeeper(root: OrcaPushKeeper.standardRoot) {
        Set(AttachedPhones.currentClients().map(\.session))
    }

    static var standardRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lostty/editions/orca", isDirectory: true)
    }

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        let text: String
    }

    @Published var settings: PushSettings { didSet { save(settings, to: settingsURL) } }
    @Published var credentials: PushSetup.Credentials { didSet { save(credentials, to: credentialsURL); review() } }
    @Published private(set) var missing: [PushSetup.Missing] = []
    /// What was sent, or held back for want of setup; newest first.
    @Published private(set) var recent: [Entry] = []

    private let root: URL
    private var pushFolder: URL { root.appendingPathComponent("push", isDirectory: true) }
    private var settingsURL: URL { root.appendingPathComponent("push.json") }
    private var credentialsURL: URL { pushFolder.appendingPathComponent("apns.json") }
    private var phonesFolder: URL { pushFolder.appendingPathComponent("phones", isDirectory: true) }
    private var ledgerURL: URL { pushFolder.appendingPathComponent("ledger.json") }
    private var statusURL: URL { pushFolder.appendingPathComponent("status.json") }

    private var ledgers: [String: PushLedger]
    private var log: NoteLog?
    private var phoneSettings: [String: PhoneNoteSettings] = [:]
    private var timer: Timer?
    private var providerToken: (token: String, made: Date)?
    private let tmux = DispatchQueue(label: "Lostty push", qos: .utility)
    /// Session ids a phone has open; runs tmux, off the main thread.
    private let openOnPhone: @Sendable () -> Set<String>

    init(root: URL, openOnPhone: @escaping @Sendable () -> Set<String>) {
        self.root = root
        self.openOnPhone = openOnPhone
        settings = Self.load(PushSettings.self, from: root.appendingPathComponent("push.json")) ?? PushSettings()
        credentials = Self.load(PushSetup.Credentials.self, from: root.appendingPathComponent("push/apns.json"))
            ?? PushSetup.Credentials()
        ledgers = Self.load([String: PushLedger].self, from: root.appendingPathComponent("push/ledger.json")) ?? [:]
    }

    /// The notes keeper saved `log`: review it now, and every 30 s after,
    /// so a note held back while you were at the Mac goes once you leave.
    func notesChanged(_ log: NoteLog, phones: [String: PhoneNoteSettings]) {
        self.log = log
        phoneSettings = phones
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.review() }
            }
        }
        review()
    }

    func review() {
        let tokens = loadTokens()
        missing = PushSetup.missing(
            credentials, keyFileExists: credentials.keyPath.map(FileManager.default.fileExists) ?? false,
            phoneTokens: tokens.count)
        writeStatus()
        guard let log, !tokens.isEmpty else { return }
        let openOnPhone = openOnPhone
        tmux.async {
            let open = openOnPhone()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.review(log, tokens: tokens, openOnPhone: open) }
            }
        }
    }

    private func review(_ log: NoteLog, tokens: [APNs.PhoneToken], openOnPhone: Set<String>) {
        let moment = PushMoment(now: Date(), macIdle: Self.macIdle(), openOnPhone: openOnPhone)
        var changed = false
        for phone in tokens {
            let delivery = phoneSettings[phone.phoneID]?.settings.waiting ?? .wave
            var ledger = ledgers[phone.phoneID] ?? PushLedger()
            let outs = ledger.review(log, delivery: delivery, settings: settings, at: moment)
            guard !outs.isEmpty else { continue }
            ledgers[phone.phoneID] = ledger
            changed = true
            let badge = log.unreadCount(showing: phoneSettings[phone.phoneID]?.settings.shown ?? [.waiting, .build])
            for out in outs { deliver(out, badge: badge, to: phone) }
        }
        if changed { save(ledgers, to: ledgerURL) }
    }

    private func deliver(_ out: PushOut, badge: Int, to phone: APNs.PhoneToken) {
        let what: String
        switch out {
        case .alert(let alert): what = "\(alert.attention.title): \(alert.title) · \(alert.body)"
        case .dismiss: what = "Took a banner away (read here)"
        }
        guard missing.isEmpty, let request = try? request(out, badge: badge, to: phone) else {
            note("Held, push isn't set up · \(what)")
            return
        }
        Task {
            do {
                let (body, response) = try await URLSession.shared.data(for: request)
                switch APNs.answer(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body) {
                case .sent: note("Sent to \(phone.name) · \(what)")
                case .tokenGone:
                    try? FileManager.default.removeItem(at: phonesFolder.appendingPathComponent("\(phone.phoneID).json"))
                    note("\(phone.name) no longer takes pushes; it sends a new token when push is turned on again")
                case .failed(let reason): note("Apple refused it (\(reason)) · \(what)")
                }
            } catch {
                note("Couldn't reach Apple (\(error.localizedDescription)) · \(what)")
            }
        }
    }

    private func request(_ out: PushOut, badge: Int, to phone: APNs.PhoneToken) throws -> URLRequest {
        guard let keyID = credentials.keyID, let teamID = credentials.teamID, let path = credentials.keyPath else {
            throw APNs.SigningError.unreadableKey
        }
        // Apple takes a provider token for an hour; make a new one well before.
        if providerToken.map({ Date().timeIntervalSince($0.made) > 40 * 60 }) ?? true {
            let pem = try String(contentsOfFile: path, encoding: .utf8)
            providerToken = (try APNs.providerToken(keyPEM: pem, keyID: keyID, teamID: teamID, issuedAt: Date()), Date())
        }
        return try APNs.request(out, badge: badge, to: phone, providerToken: providerToken!.token)
    }

    private func note(_ text: String) {
        recent.insert(Entry(date: Date(), text: text), at: 0)
        if recent.count > 20 { recent.removeLast(recent.count - 20) }
    }

    private func loadTokens() -> [APNs.PhoneToken] {
        let files = (try? FileManager.default.contentsOfDirectory(at: phonesFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { Self.load(APNs.PhoneToken.self, from: $0) }
            .sorted { $0.phoneID < $1.phoneID }
    }

    private func writeStatus() {
        let status = PushStatus(missing: missing.map(\.title), checked: Date())
        let old = (try? Data(contentsOf: statusURL)).flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(PushStatus.parse)
        guard old?.missing != status.missing else { return }
        try? FileManager.default.createDirectory(at: pushFolder, withIntermediateDirectories: true)
        try? status.json().write(to: statusURL, options: .atomic)
    }

    /// Since the last keyboard or mouse input on this Mac.
    private static func macIdle() -> TimeInterval? {
        guard let any = CGEventType(rawValue: ~0) else { return nil }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    private static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

/// Phone Access → Push to iPhone: what push still needs, each with where
/// to get it, and the rules it follows.
struct OrcaPushSetupSection: View {
    @ObservedObject private var keeper = OrcaPushKeeper.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Push to iPhone").font(LosttyFont.title).foregroundStyle(LosttyTheme.textPrimary)
            Text(keeper.missing.isEmpty
                ? "Ready. Waiting notes push to phones that chose Notify + Push."
                : "Set Up Push: \(keeper.missing.count) thing\(keeper.missing.count == 1 ? "" : "s") only you can do.")
                .font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
            LosttyCard(padding: 4) {
                VStack(spacing: 0) {
                    row(.authKey) {
                        TextField("Key ID", text: bind(\.keyID)).textFieldStyle(.roundedBorder).frame(width: 110)
                        Button("Choose .p8…", action: chooseKey).buttonStyle(.lostty(.secondary))
                    }
                    divider
                    row(.teamID) {
                        TextField("Team ID", text: bind(\.teamID)).textFieldStyle(.roundedBorder).frame(width: 110)
                    }
                    divider
                    row(.pushAppID) {
                        Toggle("Done", isOn: Binding(
                            get: { keeper.credentials.appIDReady == true },
                            set: { keeper.credentials.appIDReady = $0 }))
                    }
                    divider
                    row(.phoneToken) { EmptyView() }
                }
            }
            LosttyCard {
                VStack(alignment: .leading, spacing: 8) {
                    Stepper(
                        keeper.settings.macIdleMinutes == 0
                            ? "Push even while I'm using this Mac"
                            : "Push only after this Mac is idle \(keeper.settings.macIdleMinutes) min",
                        value: $keeper.settings.macIdleMinutes, in: 0...30)
                    Toggle("Only when a terminal needs me, not when it's done", isOn: $keeper.settings.onlyNeedsYou)
                    Stepper(
                        "At most one push per terminal every \(keeper.settings.cooldownSeconds) s",
                        value: $keeper.settings.cooldownSeconds, in: 0...600, step: 30)
                    Text("Never while that terminal is open on a phone. A note read anywhere takes its banner away.")
                        .font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
                }
                .font(LosttyFont.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !keeper.recent.isEmpty {
                Text("Recent").font(LosttyFont.bodyEmphasis).foregroundStyle(LosttyTheme.textPrimary)
                ForEach(keeper.recent) { entry in
                    Text("\(entry.date.formatted(date: .omitted, time: .shortened))  \(entry.text)")
                        .font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
                }
            }
        }
        .onAppear { keeper.review() }
    }

    private var divider: some View { Rectangle().fill(LosttyTheme.hairline).frame(height: 1) }

    private func row(_ item: PushSetup.Missing, @ViewBuilder trailing: () -> some View) -> some View {
        StatusRow(status: keeper.missing.contains(item) ? .missing : .ok, title: item.title, detail: item.detail, trailing: trailing)
            .padding(.horizontal, 12)
    }

    private func bind(_ field: WritableKeyPath<PushSetup.Credentials, String?>) -> Binding<String> {
        Binding(
            get: { keeper.credentials[keyPath: field] ?? "" },
            set: { keeper.credentials[keyPath: field] = $0.trimmingCharacters(in: .whitespaces) })
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "p8") ?? .data]
        panel.message = "Choose the APNs auth key (AuthKey_XXXXXXXXXX.p8) you downloaded from Apple."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        keeper.credentials.keyPath = url.path
        // Apple names the file after the key: AuthKey_<Key ID>.p8.
        let name = url.deletingPathExtension().lastPathComponent
        if keeper.credentials.keyID?.isEmpty != false, name.hasPrefix("AuthKey_") {
            keeper.credentials.keyID = String(name.dropFirst("AuthKey_".count))
        }
    }
}
#endif
