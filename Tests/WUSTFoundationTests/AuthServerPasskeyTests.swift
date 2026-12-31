import CryptoKit
import Foundation
import Testing
@testable import WUSTFoundation

struct AuthServerPasskeyTests {
    private func context(rp: String = "auth.wust.edu.cn") throws -> AuthServerPasskeyService.Context {
        let object: [String: Any] = ["result": ["request": ["requestId": "synthetic-request",
            "sessionToken": "synthetic-token", "publicKeyCredentialRequestOptions": [
                "challenge": AuthServerPasskeyService.encode(Data(repeating: 1, count: 32)), "rpId": rp,
                "allowCredentials": [["type": "public-key", "id": "AQID"]], "timeout": 60_000]]]]
        return try AuthServerPasskeyService.parseRequest(JSONSerialization.data(withJSONObject: object))
    }

    @Test func validatesChallengeOriginAndUserVerification() throws {
        let request = try context().options
        func assertion(origin: String = "https://auth.wust.edu.cn", challenge: Data? = nil,
                       flags: UInt8 = 5) throws -> AuthServerPasskeyAssertion {
            let client: [String: Any] = ["type": "webauthn.get", "origin": origin,
                "challenge": AuthServerPasskeyService.encode(challenge ?? request.challenge), "crossOrigin": false]
            var auth = Data(SHA256.hash(data: Data(request.relyingPartyID.utf8)))
            auth.append(flags)
            auth.append(contentsOf: [0, 0, 0, 0])
            return AuthServerPasskeyAssertion(credentialID: Data([1, 2, 3]), authenticatorData: auth,
                clientDataJSON: try JSONSerialization.data(withJSONObject: client), signature: Data([1]))
        }
        let valid = try assertion()
        try AuthServerPasskeyService.validate(valid, for: request)
        let submission = try AuthServerPasskeyService.submission(valid, context: context(),
            fields: ["cllt": "fidoLogin", "execution": "e1s1", "_eventId": "submit"],
            binding: AuthServerPasskeyBinding(userID: "synthetic-user", deviceID: "synthetic-device"),
            loginURL: URL(string: "https://auth.wust.edu.cn/authserver/login")!)
        #expect(submission.value(forHTTPHeaderField: "User-Agent")?.contains(" WF ") == true)
        var form = URLComponents()
        form.percentEncodedQuery = String(decoding: submission.httpBody!, as: UTF8.self)
        let fields = Dictionary(uniqueKeysWithValues: form.queryItems!.map { ($0.name, $0.value!) })
        #expect(fields["cllt"] == "fidoLogin")
        #expect(fields["username"] == "synthetic-user")
        let envelope = try JSONSerialization.jsonObject(with: Data(fields["responseJson"]!.utf8)) as! [String: Any]
        #expect(envelope["requestId"] as? String == "synthetic-request")
        #expect(envelope["sessionToken"] as? String == "synthetic-token")
        let credential = envelope["credential"] as! [String: Any]
        #expect(credential["id"] as? String == "AQID")
        let response = credential["response"] as! [String: Any]
        #expect(response["userHandle"] is NSNull)
        for invalid in [try assertion(origin: "https://example.com"),
                        try assertion(challenge: Data(repeating: 2, count: 32)), try assertion(flags: 1), try assertion(flags: 0)] {
            #expect(throws: AuthServerPasskeyError.invalidAssertion) {
                try AuthServerPasskeyService.validate(invalid, for: request)
            }
        }
        #expect { try context(rp: "example.com") } throws: {
            ($0 as? WUSTFailure)?.reason == .format && ($0 as? WUSTFailure)?.fieldPath.last == "rpId"
        }
    }

    @Test func passkeyRequestReportsExactFieldFailures() throws {
        let optionsKey = "publicKeyCredentialRequestOptions"
        let prefix = ["result", "request"]
        let valid = AuthServerPasskeyService.encode(Data(repeating: 7, count: 32))
        let cases: [([String: Any], [String], WUSTFailureReason)] = [
            ([:], ["requestId"], .missing),
            (["requestId": NSNull()], ["requestId"], .null),
            (["requestId": 3], ["requestId"], .type),
            (["requestId": ""], ["requestId"], .format),
            (["requestId": "fake"], [optionsKey], .missing),
            (["requestId": "fake", optionsKey: 1], [optionsKey], .type),
            (["requestId": "fake", optionsKey: [:]], [optionsKey, "challenge"], .missing),
            (["requestId": "fake", optionsKey: ["challenge": NSNull()]], [optionsKey, "challenge"], .null),
            (["requestId": "fake", optionsKey: ["challenge": false]], [optionsKey, "challenge"], .type),
            (["requestId": "fake", optionsKey: ["challenge": "AQID"]], [optionsKey, "challenge"], .format),
            (["requestId": "fake", optionsKey: ["challenge": valid, "timeout": true]], [optionsKey, "timeout"], .type),
            (["requestId": "fake", optionsKey: ["challenge": valid], "sessionToken": 5], ["sessionToken"], .type)
        ]
        for (request, suffix, reason) in cases {
            let bytes = try JSONSerialization.data(withJSONObject: ["result": ["request": request]])
            #expect { try AuthServerPasskeyService.parseRequest(bytes) } throws: {
                guard let failure = $0 as? WUSTFailure else { return false }
                return failure.operation == .login && failure.reason == reason && failure.fieldPath == prefix + suffix
            }
        }
    }

    @Test func buildsOfficialFidoFormWithoutPassword() throws {
        let loginURL = URL(string: "https://auth.wust.edu.cn/authserver/login?service=example")!
        let fields = try AuthServerPasskeyService.formFields(html: """
        <div id="fidoLoginDiv"><form method="post" action="/authserver/login">
        <input type="hidden" name="execution" value="e1s1">
        <input type="hidden" name="cllt" value="fidoLogin">
        <input type="hidden" name="_eventId" value="submit">
        <input type="hidden" name="dllt" value="generalLogin">
        <input type="hidden" name="password" value="must-not-submit">
        </form></div>
        """, loginURL: loginURL)
        #expect(fields["password"] == nil)
        #expect(fields["cllt"] == "fidoLogin")
        #expect(throws: AuthServerPasskeyError.unavailable) {
            try AuthServerPasskeyService.formFields(html: "<form id='pwdFromId'></form>", loginURL: loginURL)
        }
        #expect(String(describing: AuthServerPasskeyBinding(userID: "secret-user", deviceID: "secret-device"))
            == "AuthServerPasskeyBinding(<redacted>)")
    }
}

#if canImport(LocalAuthentication)
extension AuthServerPasskeyTests {
    @Test @MainActor func localRegistrationRejectsForeignRPBeforeCreatingAnyKey() async throws {
        let authenticator = LocalPasskeyAuthenticator()
        let options: [String: Any] = ["rp": ["id": "example.com"],
            "user": ["id": "AQID"], "challenge": AuthServerPasskeyService.encode(Data(repeating: 1, count: 32)),
            "pubKeyCredParams": [["type": "public-key", "alg": -7]]]
        do {
            _ = try await authenticator.create(optionsJSON: JSONSerialization.data(withJSONObject: options))
            Issue.record("A foreign relying party must be rejected before OS authorization")
        } catch let failure as WUSTFailure { #expect(failure.code == .unavailable) }
    }

    @Test func coseEncodingUsesCBORNegativeAlgorithmAndCoordinateLengths() {
        #expect(CBOR.integer(-7) == Data([0x26]))
        #expect(CBOR.bytes(Data(repeating: 1, count: 32)).prefix(2) == Data([0x58, 0x20]))
        #expect(CBOR.map([(CBOR.integer(1), CBOR.integer(2)),
                          (CBOR.integer(3), CBOR.integer(-7)),
                          (CBOR.integer(-1), CBOR.integer(1))]) == Data([0xA3, 1, 2, 3, 0x26, 0x20, 1]))
    }
}
#endif
