import Foundation

/// The Mac's push settings (`editions/orca/push.json`), Orca's rules with
/// Lostty's numbers.
public struct PushSettings: Codable, Equatable, Sendable {
    /// Push only once the Mac has had no keyboard or mouse input for this
    /// long: you're not at it. 0 pushes whatever the Mac is doing.
    public var macIdleMinutes: Int
    /// Push only terminals that need you, not finished turns.
    public var onlyNeedsYou: Bool
    /// After a push for a terminal, no other push of the same kind for it
    /// this long.
    public var cooldownSeconds: Int

    public init(macIdleMinutes: Int = 2, onlyNeedsYou: Bool = false, cooldownSeconds: Int = 60) {
        self.macIdleMinutes = macIdleMinutes
        self.onlyNeedsYou = onlyNeedsYou
        self.cooldownSeconds = cooldownSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let start = PushSettings()
        macIdleMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .macIdleMinutes) ?? start.macIdleMinutes)
        onlyNeedsYou = try c.decodeIfPresent(Bool.self, forKey: .onlyNeedsYou) ?? start.onlyNeedsYou
        cooldownSeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .cooldownSeconds) ?? start.cooldownSeconds)
    }
}

/// One banner for the phone, from a waiting note.
public struct PushAlert: Codable, Equatable, Sendable {
    public static let titleLimit = 80
    public static let bodyLimit = 180

    public var noteID: UUID
    public var sessionID: String?
    public var attention: Attention
    public var title: String
    public var body: String

    /// Whitespace squashed to single spaces, then clipped with "…", as
    /// Orca's.
    public static func clip(_ text: String, to limit: Int) -> String {
        let squashed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard squashed.count > limit else { return squashed }
        return String(squashed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}

/// What the Mac knows when it reviews the notes.
public struct PushMoment: Sendable {
    public var now: Date
    /// Since the Mac's last keyboard or mouse input; nil when it can't
    /// tell, which never holds a push back.
    public var macIdle: TimeInterval?
    /// Terminals a phone has open right now (session ids).
    public var openOnPhone: Set<String>

    public init(now: Date, macIdle: TimeInterval?, openOnPhone: Set<String>) {
        self.now = now
        self.macIdle = macIdle
        self.openOnPhone = openOnPhone
    }
}

/// What to send.
public enum PushOut: Equatable, Sendable {
    case alert(PushAlert)
    /// Take this note's banner off the phone's lock screen: it was read
    /// or deleted somewhere else.
    case dismiss(UUID)
}

/// What the Mac has pushed, so each waiting episode pushes once and a note
/// read anywhere takes its banner away. Reviewing the same notes twice
/// sends nothing new, so the Mac can review after every change and on a
/// timer (a note held back while you were at the Mac goes once you leave).
public struct PushLedger: Codable, Equatable, Sendable {
    /// Each pushed note's `updated` when it went: a newer one is a new
    /// episode.
    private var sent: [UUID: Date] = [:]
    /// The last push per terminal and kind, for the cooldown.
    private var last: [String: Date] = [:]

    public init() {}

    public mutating func review(
        _ log: NoteLog, delivery: NoteDelivery, settings: PushSettings, at moment: PushMoment
    ) -> [PushOut] {
        var out: [PushOut] = []
        let waiting = log.notes.filter { $0.kind == .waiting }
        for note in waiting.reversed() {
            if note.read {
                if sent.removeValue(forKey: note.id) != nil { out.append(.dismiss(note.id)) }
                continue
            }
            guard sent[note.id] != note.updated, let attention = note.waitReason?.attention,
                  holdBack(note, attention, delivery: delivery, settings: settings, at: moment) == nil
            else { continue }
            sent[note.id] = note.updated
            last[Self.key(note.sessionID, attention)] = moment.now
            out.append(.alert(PushAlert(
                noteID: note.id, sessionID: note.sessionID, attention: attention,
                title: PushAlert.clip(note.title, to: PushAlert.titleLimit),
                body: PushAlert.clip(note.body, to: PushAlert.bodyLimit))))
        }
        let kept = Set(waiting.map(\.id))
        for id in sent.keys.filter({ !kept.contains($0) }).sorted(by: { $0.uuidString < $1.uuidString }) {
            sent[id] = nil
            out.append(.dismiss(id))
        }
        return out
    }

    /// Why `note` doesn't push now, if it doesn't.
    public enum HoldBack: Equatable, Sendable {
        case pushOff
        case onlyNeedsYou
        case atTheMac
        case openOnPhone
        case coolingDown
    }

    public func holdBack(
        _ note: LosttyNote, _ attention: Attention, delivery: NoteDelivery, settings: PushSettings, at moment: PushMoment
    ) -> HoldBack? {
        if delivery != .push { return .pushOff }
        if settings.onlyNeedsYou && attention == .done { return .onlyNeedsYou }
        if let idle = moment.macIdle, idle < TimeInterval(settings.macIdleMinutes * 60) { return .atTheMac }
        if let session = note.sessionID, moment.openOnPhone.contains(session) { return .openOnPhone }
        if let at = last[Self.key(note.sessionID, attention)],
           moment.now.timeIntervalSince(at) < TimeInterval(settings.cooldownSeconds) { return .coolingDown }
        return nil
    }

    private static func key(_ session: String?, _ attention: Attention) -> String {
        "\(session ?? "")|\(attention.rawValue)"
    }
}

/// The push as APNs carries it, and as the phone reads it back when it's
/// tapped. The banner's id is the note's (apns-collapse-id), so a dismiss
/// can find it.
public enum PushPayload {
    static let key = "lostty"

    public static func json(_ out: PushOut, badge: Int?) -> [String: Any] {
        switch out {
        case .alert(let alert):
            var aps: [String: Any] = [
                "alert": ["title": alert.title, "body": alert.body],
                "sound": "default",
                "thread-id": alert.sessionID ?? "lostty",
            ]
            if let badge { aps["badge"] = badge }
            var lostty: [String: Any] = ["note": alert.noteID.uuidString, "kind": alert.attention.rawValue]
            if let session = alert.sessionID { lostty["session"] = session }
            return ["aps": aps, key: lostty]
        case .dismiss(let id):
            return ["aps": ["content-available": 1], key: ["dismiss": id.uuidString]]
        }
    }

    /// The terminal a tapped push opens, if it names one.
    public static func sessionID(in userInfo: [AnyHashable: Any]) -> String? {
        guard let lostty = userInfo[key] as? [String: Any], let session = lostty["session"] as? String,
              TmuxRemote.isSessionID(session) else { return nil }
        return session
    }

    /// The note a silent push says was read elsewhere.
    public static func dismissed(in userInfo: [AnyHashable: Any]) -> String? {
        (userInfo[key] as? [String: Any])?["dismiss"] as? String
    }
}

/// What the Mac still needs before it can push: the parts only the owner
/// can make in their Apple developer account, and a phone that sent its
/// push token.
public enum PushSetup {
    public enum Missing: Equatable, Sendable {
        /// An APNs auth key (.p8), and its Key ID.
        case authKey
        /// The Apple team that made the key.
        case teamID
        /// An explicit App ID for the phone app with Push Notifications on,
        /// and a build signed with it (the wildcard ID can't push).
        case pushAppID
        /// No paired phone has sent a push token yet.
        case phoneToken

        public var title: String {
            switch self {
            case .authKey: "An APNs auth key (.p8) and its Key ID"
            case .teamID: "Your Apple Team ID"
            case .pushAppID: "An App ID for the phone app with Push Notifications on"
            case .phoneToken: "A phone that has turned push on"
            }
        }

        public var detail: String {
            switch self {
            case .authKey:
                "Apple Developer → Certificates, IDs & Profiles → Keys → +, tick Apple Push Notifications service, "
                    + "download the .p8 (once only) and note its Key ID."
            case .teamID: "Apple Developer → Membership details → Team ID."
            case .pushAppID:
                "Identifiers → + → App ID for com.lawliang.lostty-mobile with Push Notifications ticked; then a phone "
                    + "build with the aps-environment entitlement, signed with that ID."
            case .phoneToken: "On the phone: Settings → Notifications → Push, once the build above is installed."
            }
        }
    }

    /// The Mac's push config (`editions/orca/push/apns.json`).
    public struct Credentials: Codable, Equatable, Sendable {
        public var keyID: String?
        public var teamID: String?
        /// Where the .p8 is on the Mac.
        public var keyPath: String?
        /// The owner made the App ID and installed a build signed with it.
        public var appIDReady: Bool?

        public init(keyID: String? = nil, teamID: String? = nil, keyPath: String? = nil, appIDReady: Bool? = nil) {
            self.keyID = keyID
            self.teamID = teamID
            self.keyPath = keyPath
            self.appIDReady = appIDReady
        }
    }

    public static func missing(_ credentials: Credentials, keyFileExists: Bool, phoneTokens: Int) -> [Missing] {
        var missing: [Missing] = []
        if credentials.keyID?.isEmpty != false || !keyFileExists { missing.append(.authKey) }
        if credentials.teamID?.isEmpty != false { missing.append(.teamID) }
        if credentials.appIDReady != true { missing.append(.pushAppID) }
        if phoneTokens == 0 { missing.append(.phoneToken) }
        return missing
    }
}
