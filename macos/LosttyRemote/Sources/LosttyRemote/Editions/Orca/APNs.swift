import Citadel
import CryptoKit
import Foundation

/// A push as Apple's push service (APNs) takes it, signed with the owner's
/// auth key: no server of ours in between. Only the request is built here;
/// the Mac sends it.
public enum APNs {
    /// The phone app's bundle ID: the push topic.
    public static let topic = "com.lawliang.lostty-mobile"

    /// A phone's push token, as the phone left it on the Mac
    /// (`editions/orca/push/phones/<phone id>.json`).
    public struct PhoneToken: Codable, Equatable, Sendable {
        public var phoneID: String
        public var name: String
        /// Hex.
        public var token: String
        /// A development-signed build gets its pushes from Apple's sandbox.
        public var sandbox: Bool

        public init(phoneID: String, name: String, token: String, sandbox: Bool) {
            self.phoneID = phoneID
            self.name = name
            self.token = token
            self.sandbox = sandbox
        }
    }

    public enum SigningError: Error, Equatable {
        case unreadableKey
    }

    /// The provider token: an ES256 JWT, `kid` the key's ID and `iss` the
    /// team. Apple takes one for up to an hour.
    public static func providerToken(keyPEM: String, keyID: String, teamID: String, issuedAt: Date) throws -> String {
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: keyPEM) else { throw SigningError.unreadableKey }
        let header = base64URL(Data(#"{"alg":"ES256","kid":"\#(keyID)"}"#.utf8))
        let claims = base64URL(Data(#"{"iss":"\#(teamID)","iat":\#(Int(issuedAt.timeIntervalSince1970))}"#.utf8))
        let signed = "\(header).\(claims)"
        let signature = try key.signature(for: Data(signed.utf8))
        return "\(signed).\(base64URL(signature.rawRepresentation))"
    }

    public static func request(_ out: PushOut, badge: Int?, to phone: PhoneToken, providerToken: String) throws -> URLRequest {
        let host = phone.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
        var request = URLRequest(url: URL(string: "https://\(host)/3/device/\(phone.token)")!)
        request.httpMethod = "POST"
        request.setValue("bearer \(providerToken)", forHTTPHeaderField: "authorization")
        request.setValue(topic, forHTTPHeaderField: "apns-topic")
        switch out {
        case .alert(let alert):
            request.setValue("alert", forHTTPHeaderField: "apns-push-type")
            request.setValue("10", forHTTPHeaderField: "apns-priority")
            // The banner's id on the phone, so a dismiss can take it away.
            request.setValue(alert.noteID.uuidString, forHTTPHeaderField: "apns-collapse-id")
        case .dismiss:
            request.setValue("background", forHTTPHeaderField: "apns-push-type")
            request.setValue("5", forHTTPHeaderField: "apns-priority")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: PushPayload.json(out, badge: badge), options: [.sortedKeys])
        return request
    }

    /// What Apple's answer means for the phone's token.
    public enum Answer: Equatable, Sendable {
        case sent
        /// The phone no longer takes pushes at this token: forget it.
        case tokenGone
        case failed(String)
    }

    public static func answer(status: Int, body: Data) -> Answer {
        if status == 200 { return .sent }
        let reason = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String ?? "HTTP \(status)"
        if status == 410 || reason == "BadDeviceToken" || reason == "Unregistered" { return .tokenGone }
        return .failed(reason)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The phone's side of push on the Mac: its token goes in
/// `editions/orca/push/phones/`, and the Mac's `status.json` says what
/// push still needs.
public enum PushRemote {
    /// On the Mac, through the login shell (double quotes: `$HOME` expands).
    public static let folder = "\"$HOME/Library/Application Support/Lostty/editions/orca/push\""

    /// Leaves `phone`'s token for the Mac: written under a "." name, then
    /// renamed, so the Mac never reads half a file.
    public static func saveTokenCommand(_ phone: APNs.PhoneToken) throws -> String {
        guard !phone.phoneID.isEmpty, phone.phoneID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw TmuxRemoteError.badSessionID(phone.phoneID)
        }
        let json = String(bytes: try JSONEncoder().encode(phone), encoding: .utf8) ?? ""
        let name = "\(phone.phoneID).json"
        return "d=\(folder)/phones && mkdir -p \"$d\" && printf '%s' \(TmuxRemote.shellQuote(json)) > \"$d/.\(name)\""
            + " && mv \"$d/.\(name)\" \"$d/\(name)\""
    }

    public static let statusCommand = "cat \(folder)/status.json 2>/dev/null; true"
}

/// What the Mac last found push still needs (`status.json`), for the
/// phone's Notifications screen.
public struct PushStatus: Codable, Equatable, Sendable {
    public var missing: [String]
    public var checked: Date

    public init(missing: [String], checked: Date) {
        self.missing = missing
        self.checked = checked
    }

    /// `statusCommand`'s output; nil before the Mac wrote one.
    public static func parse(_ text: String) -> PushStatus? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(PushStatus.self, from: Data(text.utf8))
    }

    public func json() -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}

@available(macOS 15, *)
extension RemoteConnection {
    public func savePushToken(_ phone: APNs.PhoneToken) async throws {
        _ = try await client.executeCommand(try PushRemote.saveTokenCommand(phone))
    }

    /// nil before the Mac has checked.
    public func pushStatus() async throws -> PushStatus? {
        PushStatus.parse(String(buffer: try await client.executeCommand(PushRemote.statusCommand)))
    }
}
