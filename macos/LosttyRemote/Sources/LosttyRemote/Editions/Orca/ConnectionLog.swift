import Foundation

/// One thing that happened to the phone's connection to the Mac.
public struct ConnectionEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Reached the Mac at `host`.
        case connected
        /// Couldn't, at `host`; `detail` says why.
        case failed
        /// The live list's connection closed without being asked to.
        case dropped
        /// Settings' Test Connection, worked or not.
        case testPassed
        case testFailed

        public var isProblem: Bool { self == .failed || self == .dropped || self == .testFailed }
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    /// The address tried: the Mac's Tailscale name or its IP; empty when
    /// not one in particular.
    public var host: String
    public var detail: String?

    public init(id: UUID = UUID(), date: Date, kind: Kind, host: String, detail: String? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.host = host
        self.detail = detail
    }
}

/// The last `limit` connection events, newest first, for Settings →
/// Connection Log (Orca's connection log).
public struct ConnectionLog: Codable, Equatable, Sendable {
    public static let limit = 50

    public private(set) var events: [ConnectionEvent]

    public init(events: [ConnectionEvent] = []) {
        self.events = Array(events.sorted { $0.date > $1.date }.prefix(Self.limit))
    }

    public mutating func record(_ event: ConnectionEvent) {
        events.insert(event, at: events.firstIndex { $0.date <= event.date } ?? events.endIndex)
        if events.count > Self.limit { events.removeLast(events.count - Self.limit) }
    }

    public mutating func clear() { events = [] }

    public static func load(_ data: Data?) -> ConnectionLog {
        guard let data, let log = try? decoder.decode(ConnectionLog.self, from: data) else { return ConnectionLog() }
        return ConnectionLog(events: log.events)
    }

    public func data() -> Data { (try? Self.encoder.encode(self)) ?? Data() }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}

@available(macOS 15, *)
extension RemoteConnection {
    /// Told of each attempt to reach a Mac, from whichever task made it.
    /// Set once, at launch, by the phone's connection log.
    nonisolated(unsafe) public static var onAttempt: (@Sendable (ConnectionEvent) -> Void)?
}
