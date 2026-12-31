import Foundation
import Testing
@testable import WUSTFoundation

struct AuthServerPasswordRecoveryTests {
    @Test func recoveryPayloadDistinguishesMalformedDataFromRejection() async throws {
        let cases: [(String, WUSTFailureReason)] = [
            ("missing", .missing), ("null", .null), ("array", .type), ("invalid", .format),
            ("empty", .format), ("rejected", .business(.denied))
        ]
        for (fixture, reason) in cases {
            let recovery = makeRecovery()
            let captcha = try await recovery.loadCaptcha()
            await #expect {
                try await recovery.identifyAccount(fixture, captcha: captcha, answer: "abcd")
            } throws: {
                guard let failure = $0 as? WUSTFailure else { return false }
                return failure.reason == reason && (fixture == "rejected" || failure.fieldPath == ["datas"])
            }
        }
    }

    @Test func smsUsesASeparateCaptchaAndOnlyResetsAfterVerification() async throws {
        let recovery = makeRecovery()
        let accountCaptcha = try await identify(recovery)
        await #expect {
            try await recovery.resetPassword(to: "Fixture123!", confirmation: "Fixture123!")
        } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
        let smsCaptcha = try await recovery.loadCaptcha()
        await #expect {
            try await recovery.sendSMS(to: "19900000000", captcha: accountCaptcha, answer: "abcd")
        } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
        #expect(try await recovery.sendSMS(to: "19900000000", captcha: smsCaptcha, answer: "abcd") == 45)
        await #expect {
            try await recovery.verifyCode("000000", via: .sms)
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        try await finish(recovery, via: .sms)
    }

    @Test func enterpriseWeChatAndMailUseTheirOwnServerTypes() async throws {
        let mail = makeRecovery()
        _ = try await identify(mail)
        #expect(try await mail.sendEmail(to: "test@example.invalid") == 45)
        await #expect {
            try await mail.verifyCode("012345", via: .email)
        } throws: { ($0 as? WUSTFailure)?.code == .staleStep }

        let weChat = makeRecovery()
        _ = try await identify(weChat)
        #expect(try await weChat.sendEnterpriseWeChatCode() == 45)
        try await finish(weChat, via: .enterpriseWeChat)
    }

    @Test func emailLinkCanResumeInANewTransaction() async throws {
        let recovery = makeRecovery()
        let root = AuthServerPasswordRecovery.website.absoluteString
        let route = "?type=email&sign=mail%2Bsign%3D&code=mail-code"
        let foreign = try #require(URL(string: "https://not-wust.invalid/#/" + route))
        let ambiguous = try #require(URL(string: root + route + "&code=other"))
        for link in [foreign, ambiguous] {
            await #expect {
                try await recovery.verifyEmailLink(link)
            } throws: { ($0 as? WUSTFailure)?.code == .input }
        }
        let rejected = try #require(URL(string: root + "?type=email&sign=mail%2Bsign%3D&code=expired"))
        await #expect {
            try await recovery.verifyEmailLink(rejected)
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        let valid = try #require(URL(string: root + route))
        #expect(try await recovery.verifyEmailLink(valid) == "fixture")
        #expect(try await recovery.passwordRequirements() == ["至少八位"])
        try await recovery.resetPassword(to: "Fixture123!", confirmation: "Fixture123!")
    }

    private func identify(_ recovery: AuthServerPasswordRecovery) async throws -> AuthServerPasswordRecovery.Captcha {
        let image = try await recovery.loadCaptcha()
        #expect(image.image == Data([0xff, 0xd8, 0xff]))
        #expect(try await recovery.identifyAccount("fixture", captcha: image, answer: "abcd") == [
            .sms, .email, .enterpriseWeChat
        ])
        return image
    }

    private func finish(_ recovery: AuthServerPasswordRecovery, via method: AuthServerPasswordRecoveryMethod) async throws {
        try await recovery.verifyCode("012345", via: method)
        #expect(try await recovery.passwordRequirements() == ["至少八位"])
        try await recovery.resetPassword(to: "Fixture123!", confirmation: "Fixture123!")
        await #expect {
            try await recovery.resetPassword(to: "Fixture123!", confirmation: "Fixture123!")
        } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
    }

    private func makeRecovery() -> AuthServerPasswordRecovery {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PasswordRecoveryProtocol.self]
        return AuthServerPasswordRecovery(sessionConfiguration: config)
    }
}

private final class PasswordRecoveryProtocol: URLProtocol, @unchecked Sendable {
    private static let key = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAzC7CvWm7ZFUFom107cniCuJQefuNbXS6yfgMj2MZm0LZAOPCPikg/3aaLucbj4mCO6awKYnEtho6iQiSwtVg4JM5LmsdViasiYqDAuM20El59l5RQrWD1mjfLzYX3mn62eT0oCD1S62C9Z7mScfwVSj4cazZFfghc7XeHELpeJxN1YbXXcZZFLBU1QXt1bzwkM2CyGbAQZb/QVOMJoeVGGPq9cKYGKsHUO2s/HGMILCsFn8OkhCBs3lWw4ifDuj9UFOtXaYEeW3e3CWvHrloJyiGcGLN79GjcY6KlLZTsaOfHI3zNngYbOEjBtCtw4LEQnezyozKy5c/FVBypM348wIDAQAB"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            #expect(url.host == "auth.wust.edu.cn")
            let isImage = url.path == "/retrieve-password/generateCaptcha"
            let data = isImage ? Data([0xff, 0xd8, 0xff]) : try JSONSerialization.data(withJSONObject: json(for: url.path))
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": isImage ? "image/jpeg" : "application/json"]
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    private func json(for path: String) throws -> [String: Any] {
        let body = try request.httpMethod == "POST" ? jsonBody() : [:]
        switch path {
        case "/retrieve-password/passwordRetrieve/checkUserInfo":
            switch body["loginNo"] as? String {
            case "missing": return ["code": "0"]
            case "null": return ["code": "0", "datas": NSNull()]
            case "array": return ["code": "0", "datas": "[]"]
            case "invalid": return ["code": "0", "datas": "{broken"]
            case "empty": return ["code": "0", "datas": [:]]
            case "rejected": return ["code": "invalid", "datas": "{broken"]
            default: break
            }
            #expect(body["loginNo"] as? String == "fixture")
            #expect(body["captcha"] as? String == "abcd")
            return ["code": "0", "datas": #"{"sign":"identified"}"#]
        case "/retrieve-password/tenant/info":
            return ["retrieveMethod": "1,2,3"]
        case "/retrieve-password/getRetrieveOtherMethod":
            #expect(body["sign"] as? String == "identified")
            return ["code": "0", "datas": ["type": "dingTalk,weixinQy"]]
        case "/retrieve-password/getPublicKey":
            return ["publicKey": Self.key]
        case "/retrieve-password/passwordRetrieve/sendCode":
            #expect(body["sign"] as? String == "identified")
            let type = try #require(body["type"] as? String)
            switch type {
            case "cellphone":
                #expect(body["captcha"] as? String == "abcd")
                try expectCiphertext(body["cellphone"])
            case "email":
                #expect((body["service"] as? String)?.hasPrefix("https%253A") == true)
                try expectCiphertext(body["email"])
            case "weixinQy":
                #expect(body["cellphone"] as? String == "")
                #expect(body["email"] as? String == "")
            default:
                Issue.record("Unexpected recovery method")
            }
            return ["code": "0", "datas": #"{"limitTime":"45","sign":"sent"}"#]
        case "/retrieve-password/passwordRetrieve/checkCode":
            #expect(body["sign"] as? String == "sent")
            if body["type"] as? String == "cellphone" { try expectCiphertext(body["cellphone"]) }
            guard body["code"] as? String == "012345" else { return ["code": "bad-code"] }
            return ["code": "0", "datas": #"{"sign":"verified"}"#]
        case "/retrieve-password/passwordRetrieve/resetLink":
            #expect(body["type"] as? String == "email")
            #expect(body["sign"] as? String == "mail+sign=")
            #expect(body["loginNo"] as? String == "")
            guard body["code"] as? String == "mail-code" else { return ["code": "expired"] }
            return ["code": "0", "datas": #"{"loginNo":"fixture","sign":"verified"}"#]
        case "/retrieve-password/realPersonAuth/getRealPersonEnable":
            return ["code": "0", "datas": false]
        case "/retrieve-password/getAllPwdRules":
            #expect(body["sign"] as? String == "verified")
            return ["code": "0", "datas": ["至少八位"]]
        case "/retrieve-password/common/passwordScoreCheck":
            #expect(body["sign"] as? String == "verified")
            try expectCiphertext(body["password"])
            return ["code": "0", "datas": ["pwdRule": 2, "pwdLength": 11, "confPwdLength": 8, "pwdKind": 4, "confPwdKind": 3]]
        case "/retrieve-password/passwordRetrieve/resetPassword":
            #expect(body["sign"] as? String == "verified")
            try expectCiphertext(body["password"])
            try expectCiphertext(body["confirmPassword"])
            return ["code": "0"]
        default:
            throw URLError(.unsupportedURL)
        }
    }

    private func expectCiphertext(_ value: Any?) throws {
        let encoded = try #require(value as? String)
        #expect(Data(base64Encoded: encoded)?.count == 256)
    }

    private func jsonBody() throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read >= 0 else { throw URLError(.cannotDecodeRawData) }
                if read == 0 { break }
                data.append(contentsOf: buffer.prefix(read))
            }
        }
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
