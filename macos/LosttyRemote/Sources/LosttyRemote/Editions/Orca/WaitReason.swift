import Foundation

/// Why a terminal waits on you, as the Mac says it (`@lostty_wait`).
/// A reason this build doesn't know (a newer Mac's "stopped", say) reads
/// as `finished`: the turn is over and nothing is asked.
public enum WaitReason: String, Codable, CaseIterable, Sendable {
    case permission
    case question
    case failed
    case finished

    public init(tag: String) {
        self = WaitReason(rawValue: tag) ?? .finished
    }

    public init(from decoder: Decoder) throws {
        self.init(tag: try decoder.singleValueContainer().decode(String.self))
    }

    /// Orca's split: anything Claude can't get past without you, or a
    /// finished turn.
    public var attention: Attention {
        self == .finished ? .done : .needsYou
    }

    /// The row's state line.
    public var title: String {
        switch self {
        case .permission: "Needs your OK"
        case .question: "Has a question"
        case .failed: "Failed"
        case .finished: "Done"
        }
    }
}

/// A waiting terminal, as the phone sorts it: it needs you (a permission
/// prompt, a question, a failure), or it's done.
public enum Attention: String, Codable, CaseIterable, Sendable {
    case needsYou
    case done

    public var title: String {
        switch self {
        case .needsYou: "Needs You"
        case .done: "Done"
        }
    }
}

extension RemoteSession {
    /// Why it waits; nil unless a Mac window shows it waiting. Without the
    /// Mac's reason, an action kept through the wait means a permission
    /// prompt (the Mac keeps one only then), else a finished turn.
    public var waitReason: WaitReason? {
        guard owner != nil, claude == .waiting else { return nil }
        if let wait { return wait }
        return action?.isEmpty == false ? .permission : .finished
    }
}

extension LosttyNote {
    /// A waiting note's reason; a note from a Mac that didn't say one
    /// reads its body, which starts "Allow? " for a permission prompt.
    public var waitReason: WaitReason? {
        guard kind == .waiting else { return nil }
        if let wait { return wait }
        return body.hasPrefix(SessionLabel.permissionPrefix) ? .permission : .finished
    }
}
