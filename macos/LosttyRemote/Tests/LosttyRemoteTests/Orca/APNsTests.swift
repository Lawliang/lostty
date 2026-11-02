import CryptoKit
import Foundation
import Testing
@testable import LosttyRemote

struct APNsTests {
    let key = P256.Signing.PrivateKey()
    let phone = APNs.PhoneToken(phoneID: "A1B2-C3", name: "iPhone 13", token: "abc123", sandbox: true)

    func decode(_ part: Substring) -> [String: Any]? {
        var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    @Test func theProviderTokenIsAnES256JWTAppleCanCheck() throws {
        let issued = Date(timeIntervalSince1970: 2_000_000_000)
        let jwt = try APNs.providerToken(keyPEM: key.pemRepresentation, keyID: "KEY1234567", teamID: "K85Z63QH48", issuedAt: issued)
        let parts = jwt.split(separator: ".")
        #expect(parts.count == 3)
        #expect(decode(parts[0])?["alg"] as? String == "ES256")
        #expect(decode(parts[0])?["kid"] as? String == "KEY1234567")
        #expect(decode(parts[1])?["iss"] as? String == "K85Z63QH48")
        #expect(decode(parts[1])?["iat"] as? Int == 2_000_000_000)
        var sig = String(parts[2]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while sig.count % 4 != 0 { sig += "=" }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: try #require(Data(base64Encoded: sig)))
        #expect(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test func aKeyThatIsntOneSaysSo() {
        #expect(throws: APNs.SigningError.unreadableKey) {
            try APNs.providerToken(keyPEM: "not a key", keyID: "K", teamID: "T", issuedAt: Date())
        }
    }

    @Test func anAlertGoesToTheSandboxWithItsNoteAsTheBannerID() throws {
        let id = UUID()
        let alert = PushAlert(noteID: id, sessionID: "$3", attention: .needsYou, title: "Fix login", body: "Allow? Run it")
        let request = try APNs.request(.alert(alert), badge: 2, to: phone, providerToken: "JWT")
        #expect(request.url?.absoluteString == "https://api.sandbox.push.apple.com/3/device/abc123")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "authorization") == "bearer JWT")
        #expect(request.value(forHTTPHeaderField: "apns-topic") == "com.lawliang.lostty-mobile")
        #expect(request.value(forHTTPHeaderField: "apns-push-type") == "alert")
        #expect(request.value(forHTTPHeaderField: "apns-collapse-id") == id.uuidString)
        let body = try #require(request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [AnyHashable: Any] })
        #expect(PushPayload.sessionID(in: body) == "$3")
        let aps = body["aps"] as? [String: Any]
        #expect((aps?["alert"] as? [String: String])?["body"] == "Allow? Run it")
    }

    @Test func aDismissIsSilent() throws {
        var release = phone
        release.sandbox = false
        let request = try APNs.request(.dismiss(UUID()), badge: nil, to: release, providerToken: "JWT")
        #expect(request.url?.host == "api.push.apple.com")
        #expect(request.value(forHTTPHeaderField: "apns-push-type") == "background")
        #expect(request.value(forHTTPHeaderField: "apns-priority") == "5")
    }

    @Test func applesAnswerSaysWhenATokenIsGone() {
        #expect(APNs.answer(status: 200, body: Data()) == .sent)
        #expect(APNs.answer(status: 410, body: Data(#"{"reason":"Unregistered"}"#.utf8)) == .tokenGone)
        #expect(APNs.answer(status: 400, body: Data(#"{"reason":"BadDeviceToken"}"#.utf8)) == .tokenGone)
        #expect(APNs.answer(status: 403, body: Data(#"{"reason":"InvalidProviderToken"}"#.utf8)) == .failed("InvalidProviderToken"))
        #expect(APNs.answer(status: 500, body: Data()) == .failed("HTTP 500"))
    }

    @Test func thePhonesTokenLandsAsAFileTheMacReads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("push-\(UUID().uuidString)")
        let command = try PushRemote.saveTokenCommand(phone)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["HOME": root.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let file = root.appendingPathComponent("Library/Application Support/Lostty/editions/orca/push/phones/A1B2-C3.json")
        #expect(try JSONDecoder().decode(APNs.PhoneToken.self, from: Data(contentsOf: file)) == phone)
        var bad = phone
        bad.phoneID = "../x"
        #expect(throws: (any Error).self) { try PushRemote.saveTokenCommand(bad) }
    }

    @Test func theMacsStatusReadsBack() {
        let status = PushStatus(missing: ["Your Apple Team ID"], checked: Date(timeIntervalSince1970: 5))
        #expect(String(bytes: status.json(), encoding: .utf8).flatMap(PushStatus.parse) == status)
        #expect(PushStatus.parse("") == nil)
    }
}
