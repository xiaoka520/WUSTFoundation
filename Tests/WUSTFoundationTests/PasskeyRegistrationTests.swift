import Foundation
import Testing
@testable import WUSTFoundation

private final class RegistrationServer: @unchecked Sendable {
    static let shared = RegistrationServer()
    private let lock = NSLock()
    struct Scenario {
        var fullDevicePagesWithoutTarget = false
        var configurationPaddingBytes = 0
        var issuesFingerprintCookie = true
        var needsVerification = true
        var methods = "email,phone"
        var verified = false
        var verifyCode = "0"
        var finishCode = "0"
        var finishStatus = 200
        var disconnectOnFinish = false
        var missingFinishOwner = false
        var rejectPostVerificationProbes = false
        var deleteCode = "0"
        var deviceQueryCode = "0"
        var deviceQueryMessage: String?
        var listedDevice = "saved-device"
        var listedOwner: String? = "personal-center-owner"
        var foreignRP = false
        var malformedRP = false
        var expired = false
        var requests: [URLRequest] = []
    }
    private var state = Scenario()
    func reset(_ change: (inout Scenario) -> Void = { _ in }) {
        lock.lock(); defer { lock.unlock() }
        state = Scenario(); change(&state)
    }
    func requests(_ suffix: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return state.requests.filter { $0.url?.path.hasSuffix(suffix) == true }
    }
    func response(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        lock.lock(); defer { lock.unlock() }
        state.requests.append(request)
        let url = request.url!
        if url.host == "bkjx.wust.edu.cn" {
            var rows = Array(repeating: Array(repeating: "synthetic", count: 5), count: 50)
            rows[2] = ["院系：示例院系", "专业：示例专业", "", "班级：示例班级", "学号：test-account"]
            CompatibilitySamples.labelStudentCard(&rows)
            let html = url.path.hasSuffix("/xsxx")
                ? "<table id='xjkpTable'><tbody>" + rows.map { "<tr>" + $0.map { "<td>" + $0 + "</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>"
                : ""
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        var object: [String: Any] = ["code": "0"]
        var image = false
        if state.expired { object = ["code": "2106040302"] }
        else {
            switch url.path {
            case "/authserver/bfp/info":
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                    headerFields: state.issuesFingerprintCookie ? ["Set-Cookie": "MULTIFACTOR_BROWSER_FINGERPRINT=synthetic-bfp; Path=/; Secure; HttpOnly"] : [:])!, Data())
            case "/personalInfo/common/getUserConf":
                object["datas"] = ["syntheticImage": String(repeating: "A", count: state.configurationPaddingBytes)]
            case "/personalInfo/personCenter/index.html":
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!, Data("<html>personal center</html>".utf8))
            case "/personalInfo/common/isUserRecheckNecessary":
                if state.verified && state.rejectPostVerificationProbes { object["code"] = "-1"; break }
                object["code"] = state.needsVerification && !state.verified ? "2106010002" : "0"
            case "/personalInfo/common/recheckApproach":
                object["datas"] = ["approachName": state.methods, "approachType": "1"]
            case "/personalInfo/accountSecurity/accountSetting":
                object["datas"] = ["telephoneNumber": "13812345678", "securityEmail": "person@example.com"]
            case "/personalInfo/systemTime":
                object["systemTime"] = "2026-12-04 13:16:49"
            case "/personalInfo/common/getSign": object["datas"] = "synthetic-sign"
            case "/personalInfo/common/sendReAuthPhoneDynamicCode", "/personalInfo/common/sendReauthEmailCode":
                object["datas"] = "120"
            case "/personalInfo/common/recheckUserInfo":
                object["code"] = state.verifyCode
                if state.verifyCode == "0" { state.verified = true }
            case "/personalInfo/captcha/checkCode": image = true
            case "/personalInfo/accountSecurity/queryAllDevices":
                object["code"] = state.deviceQueryCode
                object["message"] = state.deviceQueryMessage
                if state.verified && state.rejectPostVerificationProbes { object["code"] = "-1"; break }
                var row = ["id": state.listedDevice]
                row["userId"] = state.listedOwner
                object["datas"] = state.fullDevicePagesWithoutTarget ? Array(repeating: row, count: 10) : [row]
            case "/personalInfo/accountSecurity/deleteDevice":
                object["code"] = state.deleteCode
            case "/personalInfo/accountSecurity/startRegister":
                var options = Self.options(foreign: state.foreignRP)
                if state.malformedRP { options["rp"] = ["id": 99] }
                object["datas"] = ["request": ["requestId": "synthetic-request", "sessionToken": "synthetic-token",
                    "publicKeyCredentialCreationOptions": options]]
            case "/personalInfo/accountSecurity/finishRegister":
                if state.disconnectOnFinish { throw URLError(.networkConnectionLost) }
                object["code"] = state.finishCode
                var receipt = ["anonbiometricsd": "synthetic-device"]
                if !state.missingFinishOwner { receipt["result"] = "synthetic-school-user" }
                object["datas"] = receipt
            default: throw URLError(.unsupportedURL)
            }
        }
        let data = image ? Data([137, 80, 78, 71]) : try JSONSerialization.data(withJSONObject: object)
        return (HTTPURLResponse(url: url, statusCode: url.path.hasSuffix("/finishRegister") ? state.finishStatus : 200, httpVersion: nil,
            headerFields: ["Content-Type": image ? "image/png" : "application/json"])!, data)
    }
    static func options(foreign: Bool = false) -> [String: Any] {
        ["challenge": AuthServerPasskeyService.encode(Data(repeating: 1, count: 32)),
         "rp": ["id": foreign ? "example.com" : "auth.wust.edu.cn"],
         "user": ["id": "AQID", "name": "synthetic-user"],
         "pubKeyCredParams": [["type": "public-key", "alg": -7]], "excludeCredentials": []]
    }
    static func credential(origin: String = "https://auth.wust.edu.cn") throws -> Data {
        let client: [String: Any] = ["type": "webauthn.create", "origin": origin,
            "challenge": AuthServerPasskeyService.encode(Data(repeating: 1, count: 32)), "crossOrigin": false]
        return try JSONSerialization.data(withJSONObject: ["type": "public-key", "id": "AQID",
            "response": ["clientDataJSON": AuthServerPasskeyService.encode(try JSONSerialization.data(withJSONObject: client)),
                "attestationObject": "AQID"], "clientExtensionResults": [:]])
    }
}

private final class RegistrationProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            request.httpBody = bytes
        }
        do {
            let (response, data) = try RegistrationServer.shared.response(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

private actor RegistrationRecord {
    var created = 0
    var discarded = 0
    var active = true
    func create() throws -> Data { created += 1; return try RegistrationServer.credential() }
    func discard() { discarded += 1 }
    func deactivate() { active = false }
    func validate() throws { if !active { throw CancellationError() } }
}

@Suite(.serialized)
struct PasskeyRegistrationTests {
    private func registration(otp: Bool = false, record: RegistrationRecord = RegistrationRecord(), allowsRegistration: Bool = true) throws -> AuthServerPasskeyRegistration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RegistrationProtocol.self]
        let page = URL(string: "https://auth.wust.edu.cn/personalInfo/personCenter/index.html")!
        for (name, value) in [("REFERERCE_TOKEN", "synthetic-csrf"), ("XSRF-TOKEN", "synthetic-xsrf"), ("WIS_PER_ENC", "0123456789abcdef")] {
            let cookie = HTTPCookie(properties: [.domain: "auth.wust.edu.cn", .path: "/", .name: name, .value: value, .secure: "TRUE"])!
            configuration.httpCookieStorage?.setCookies([cookie], for: page, mainDocumentURL: page)
        }
        return try AuthServerPasskeyRegistration(deviceName: "FiveEggs", applicationName: "FiveEggs", allowsRegistration: allowsRegistration, session: URLSession(configuration: configuration),
            validateOwner: { try await record.validate() }, otpCode: { _ in otp ? "123456" : nil })
    }

    @Test func realisticMultiMegabyteConfigurationDoesNotBlockRemoval() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.configurationPaddingBytes = 2_300_000; $0.needsVerification = false }
        let flow = try registration(allowsRegistration: false)
        guard case .removed = try await flow.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device")) else {
            Issue.record("A configuration of the observed live size must allow removal to continue"); return
        }
        #expect(server.requests("queryAllDevices").count == 1)
        #expect(server.requests("deleteDevice").count == 1)
        #expect(server.requests("startRegister").isEmpty)
        #expect(server.requests("finishRegister").isEmpty)
    }

    @Test func excessiveConfigurationStillStopsBeforeDeviceOperations() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.configurationPaddingBytes = 8_000_001 }
        let flow = try registration(allowsRegistration: false)
        await #expect {
            try await flow.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device"))
        } throws: { ($0 as? WUSTFailure)?.code == .tooLarge }
        #expect(server.requests("queryAllDevices").isEmpty)
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("startRegister").isEmpty)
    }

    @Test func browserBootstrapUsesEmptyBodyCookieHandshakeBeforeQueryingDevices() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false }
        let flow = try registration(allowsRegistration: false)
        guard case .removed = try await flow.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device")) else {
            Issue.record("Expected removal"); return
        }
        let paths = server.requests("").compactMap { $0.url?.path }
        #expect(Array(paths.prefix(4)) == ["/authserver/bfp/info", "/personalInfo/personCenter/index.html",
            "/personalInfo/common/getUserConf", "/personalInfo/accountSecurity/queryAllDevices"])
        let request = try #require(server.requests("/bfp/info").first)
        let fingerprint = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "bfp" })?.value)
        #expect(fingerprint.range(of: #"\A[a-f0-9]{32}\z"#, options: .regularExpression) != nil)
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains(" FiveEggs ") == true)
        #expect(server.requests("/bfp/info").count == 1)
        #expect(server.requests("finishRegister").isEmpty)
    }

    @Test func deviceQueryRejectionReportsSanitizedServerReasonWithoutDeleting() async throws {
        let server = RegistrationServer.shared
        server.reset {
            $0.deviceQueryCode = "-1"
            $0.deviceQueryMessage = "系统异常，账号 test-user@school.example 参数 12345678901 请稍后重试"
        }
        let flow = try registration(allowsRegistration: false)
        do {
            _ = try await flow.removeCore(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device"))
            Issue.record("Expected query rejection")
        } catch PasskeyRegistrationError.requestRejected(let endpoint, let code, let reason) {
            #expect(endpoint == "/accountSecurity/queryAllDevices")
            #expect(code == "-1")
            let text = try #require(reason)
            #expect(text.contains("系统异常"))
            #expect(!text.contains("test-user"))
            #expect(!text.contains("12345678901"))
        }
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("startRegister").isEmpty)
    }

    @Test func inspectingBindingIsReadOnlyAndDoesNotRequestVerification() async throws {
        let server = RegistrationServer.shared
        server.reset()
        let flow = try registration(allowsRegistration: false)
        #expect(try await flow.isRegistered(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device")))
        #expect(try await !flow.isRegistered(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "absent-device")))
        #expect(server.requests("isUserRecheckNecessary").isEmpty)
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("startRegister").isEmpty)
        #expect(server.requests("sendReAuthPhoneDynamicCode").isEmpty)
        #expect(server.requests("sendReauthEmailCode").isEmpty)
    }

    @Test func missingBrowserIdentityCookieStopsBeforeDeviceQueryOrMutation() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.issuesFingerprintCookie = false }
        let flow = try registration(allowsRegistration: false)
        await #expect {
            try await flow.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device"))
        } throws: { ($0 as? WUSTFailure)?.code == .unavailable }
        #expect(server.requests("queryAllDevices").isEmpty)
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("startRegister").isEmpty)
    }

    @Test func removalWaitsForVerificationAndDeletesOnlyTheSavedBinding() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.rejectPostVerificationProbes = true }
        let flow = try registration()
        let binding = AuthServerPasskeyBinding(userID: "saved-user", deviceID: "saved-device")
        guard case .verificationRequired(let challenge) = try await flow.remove(binding: binding) else {
            Issue.record("Expected verification"); return
        }
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("sendReAuthPhoneDynamicCode").isEmpty)
        #expect(server.requests("sendReauthEmailCode").isEmpty)
        try await flow.submitVerification(method: .email, code: "123456", challengeID: challenge.id)
        guard case .removed = try await flow.remove(binding: binding) else {
            Issue.record("Expected removal"); return
        }
        let request = try #require(server.requests("deleteDevice").first)
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(body["id"] as? String == "saved-device")
        #expect(body["response"] as? String == "personal-center-owner")
        #expect(server.requests("startRegister").isEmpty)
        #expect(server.requests("isUserRecheckNecessary").count == 1)
        #expect(server.requests("queryAllDevices").count == 1)
        guard case .removed = try await flow.remove(binding: binding) else { Issue.record("Expected idempotent removal"); return }
        #expect(server.requests("deleteDevice").count == 1)
        let paths = server.requests("").compactMap { $0.url?.lastPathComponent }
        #expect(Array(paths.suffix(2)) == ["recheckUserInfo", "deleteDevice"])
        let ua = try #require(request.value(forHTTPHeaderField: "User-Agent"))
        #expect(ua.contains(" FiveEggs "))
        #expect(server.requests("isUserRecheckNecessary").allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == ua })
    }

    @Test func removalOnlyFlowCannotRegisterEvenWhenCallerMistakesTheOperation() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false }
        let flow = try registration(allowsRegistration: false)
        await #expect {
            try await flow.register(createCredential: { _ in
                Issue.record("Removal must never invoke credential creation")
                return try RegistrationServer.credential()
            })
        } throws: { ($0 as? WUSTFailure)?.code == .input }
        #expect(server.requests("index.html").isEmpty)
        #expect(server.requests("startRegister").isEmpty)
        #expect(server.requests("finishRegister").isEmpty)
        guard case .removed = try await flow.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device")) else {
            Issue.record("Expected removal"); return
        }
        #expect(server.requests("deleteDevice").count == 1)
        #expect(server.requests("finishRegister").isEmpty)
    }

    @Test func paginationCapDoesNotPretendThatADeviceWasRevoked() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.fullDevicePagesWithoutTarget = true; $0.listedDevice = "another-device" }
        let flow = try registration(allowsRegistration: false)
        await #expect {
            try await flow.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device"))
        } throws: { ($0 as? WUSTFailure)?.code == .partial }
        #expect(server.requests("queryAllDevices").count == 20)
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("startRegister").isEmpty)
    }

    @Test func missingDeviceOrMissingOwnerNeverSendsDeletion() async throws {
        let server = RegistrationServer.shared
        let binding = AuthServerPasskeyBinding(userID: "login-handle", deviceID: "saved-device")
        server.reset { $0.needsVerification = false; $0.listedDevice = "" }
        let malformed = try registration()
        await #expect { try await malformed.remove(binding: binding) } throws: {
            ($0 as? WUSTFailure)?.fieldPath == ["datas", "id"]
        }
        #expect(server.requests("deleteDevice").isEmpty)
        server.reset { $0.needsVerification = false; $0.listedDevice = "another-device" }
        let missing = try registration()
        guard case .removed = try await missing.remove(binding: binding) else {
            Issue.record("Confirmed remote absence should permit local cleanup"); return
        }
        #expect(server.requests("deleteDevice").isEmpty)
        #expect(server.requests("isUserRecheckNecessary").isEmpty)
        server.reset { $0.needsVerification = false; $0.listedOwner = nil }
        let noOwner = try registration()
        await #expect { try await noOwner.remove(binding: binding) } throws: { ($0 as? WUSTFailure)?.code == .missing }
        #expect(server.requests("deleteDevice").isEmpty)
    }

    @Test func minusOneIdentifiesVerificationFailureVersusDeletionFailure() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.verifyCode = "-1" }
        let flow = try registration(allowsRegistration: false)
        let binding = AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device")
        guard case .verificationRequired(let challenge) = try await flow.remove(binding: binding) else {
            Issue.record("Expected verification"); return
        }
        await #expect {
            try await flow.submitVerification(method: .email, code: "123456", challengeID: challenge.id)
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        #expect(server.requests("deleteDevice").isEmpty)
        server.reset { $0.needsVerification = false; $0.deleteCode = "-1" }
        let deletion = try registration(allowsRegistration: false)
        await #expect {
            try await deletion.remove(binding: binding)
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        #expect(server.requests("deleteDevice").count == 1)
        #expect(server.requests("finishRegister").isEmpty)
    }

    @Test func removalRejectionAndLogoutAreNotReportedAsSuccess() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false; $0.deleteCode = "DENIED" }
        let record = RegistrationRecord()
        let flow = try registration(record: record)
        let binding = AuthServerPasskeyBinding(userID: "saved-user", deviceID: "saved-device")
        await #expect {
            try await flow.remove(binding: binding)
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        await record.deactivate()
        await #expect(throws: CancellationError.self) { try await flow.remove(binding: binding) }
        #expect(server.requests("deleteDevice").count == 1)
    }

    @Test func applicationIdentityValidatesHeadersAndRandomizesFlows() throws {
        let first = try PasskeyApplicationIdentity(applicationName: "FiveEggs")
        let second = try PasskeyApplicationIdentity(applicationName: "FiveEggs")
        // Device management rejects mobile UAs ("当前设备不支持此功能"); every platform must
        // send the desktop-compatible prefix, with the app name/UUID kept as origin label.
        #expect(first.userAgent.hasPrefix("Mozilla/5.0 (Macintosh;"))
        #expect(!first.userAgent.contains("Mobile/"))
        #expect(!first.userAgent.contains("iPhone;"))
        #expect(first.userAgent.contains(" FiveEggs "))
        #expect(first.userAgent != second.userAgent)
        // "FiveEggs <six characters>" from the unambiguous alphabet.
        let code = String(first.sourceIdentifier.dropFirst("FiveEggs ".count))
        #expect(code.count == PasskeyApplicationIdentity.codeLength)
        #expect(code.allSatisfy { PasskeyApplicationIdentity.codeAlphabet.contains($0) })
        #expect(first.sourceIdentifier.hasPrefix("FiveEggs "))
        // No application name: the library labels itself "WF <code>".
        let unnamed = try PasskeyApplicationIdentity()
        #expect(unnamed.sourceIdentifier.hasPrefix("WF "))
        #expect(String(unnamed.sourceIdentifier.dropFirst(3)).count == PasskeyApplicationIdentity.codeLength)
        for name in ["App\r\nInjected: x", "Two Words", String(repeating: "a", count: 129)] {
            #expect(throws: PasskeyRegistrationError.invalidApplicationName) {
                try PasskeyApplicationIdentity(applicationName: name)
            }
        }
    }

    @Test func smsChallengeResumesWithoutAWebViewAndPreservesOfficialEnvelope() async throws {
        let server = RegistrationServer.shared
        server.reset()
        let flow = try registration()
        guard case .verificationRequired(let challenge) = try await flow.register(createCredential: { _ in try RegistrationServer.credential() }) else {
            Issue.record("Expected native verification challenge"); return
        }
        #expect(challenge.methods == [.email, .phone])
        #expect(challenge.maskedPhone == "138****78")
        #expect(challenge.maskedEmail == "p***@example.com")
        #expect(server.requests("startRegister").isEmpty)
        let receipt = try await flow.sendVerificationCode(method: .phone, challengeID: challenge.id)
        #expect(receipt.resendAfterSeconds == 120)
        try await flow.submitVerification(method: .phone, code: "654321", challengeID: challenge.id)
        guard case .registered(let result) = try await flow.register(createCredential: { _ in try RegistrationServer.credential() }) else {
            Issue.record("Expected completed registration"); return
        }
        #expect(result.binding.userID == "synthetic-school-user")
        #expect(result.binding.deviceID == "synthetic-device")
        #expect(result.credentialID == Data([1, 2, 3]))
        let finish = try #require(server.requests("finishRegister").last)
        #expect(finish.value(forHTTPHeaderField: "User-Agent")?.contains(" FiveEggs ") == true)
        #expect(finish.value(forHTTPHeaderField: "refererToken") == "synthetic-csrf")
        #expect(finish.value(forHTTPHeaderField: "X-XSRF-TOKEN") == "synthetic-xsrf")
        let finishBody = try #require(finish.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: finishBody) as? [String: Any])
        #expect((body["deviceName"] as? String) == String(finish.value(forHTTPHeaderField: "User-Agent")!.suffix(15)))
        #expect(body["anonbiometricsd"] is NSNull)
        let response = try #require(body["response"] as? String)
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        #expect(envelope["requestId"] as? String == "synthetic-request")
        #expect(envelope["sessionToken"] as? String == "synthetic-token")
        _ = try await flow.register(createCredential: { _ in Issue.record("Completed flow must not create another key"); return Data() })
        #expect(server.requests("finishRegister").count == 1)
    }

    @Test func confirmedOTPIsUsedOnlyWhenOfferedAndFailureBecomesHumanChallenge() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.methods = "otp,phone" }
        let flow = try registration(otp: true)
        guard case .registered = try await flow.register(createCredential: { _ in try RegistrationServer.credential() }) else {
            Issue.record("Confirmed OTP should complete verification"); return
        }
        #expect(server.requests("recheckUserInfo").count == 1)
        #expect(server.requests("sendReAuthPhoneDynamicCode").isEmpty)

        server.reset { $0.methods = "otp,phone"; $0.verifyCode = "BAD_OTP" }
        let failed = try registration(otp: true)
        for _ in 0..<2 {
            guard case .verificationRequired(let challenge) = try await failed.register(createCredential: { _ in Issue.record("No key before verification"); return Data() }) else {
                Issue.record("Rejected OTP must return a human challenge"); return
            }
            #expect(challenge.automaticOTPRejected)
        }
        #expect(server.requests("recheckUserInfo").count == 1)
    }

    @Test func malformedRPDoesNotFallBackToSchoolOrigin() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false; $0.malformedRP = true }
        let record = RegistrationRecord()
        let flow = try registration(record: record)
        await #expect {
            try await flow.register(createCredential: { _ in try await record.create() })
        } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.reason == .type && failure.fieldPath == ["datas", "request", "publicKeyCredentialCreationOptions", "rp", "id"]
        }
        #expect(await record.created == 0)
        #expect(server.requests("finishRegister").isEmpty)
    }

    @Test func rejectsForeignRPBeforeCreatingAKeyAndDiscardsInvalidOrigin() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false; $0.foreignRP = true }
        let record = RegistrationRecord()
        let foreign = try registration(record: record)
        await #expect {
            try await foreign.register(createCredential: { _ in try await record.create() })
        } throws: { ($0 as? WUSTFailure)?.code == .format }
        #expect(await record.created == 0)
        server.reset { $0.needsVerification = false }
        let invalid = try registration(record: record)
        await #expect {
            try await invalid.register(createCredential: { _ in try RegistrationServer.credential(origin: "https://example.com") },
                discardCredential: { _ in await record.discard() })
        } throws: { ($0 as? WUSTFailure)?.code == .format }
        #expect(await record.discarded == 1)
        #expect(server.requests("finishRegister").isEmpty)
    }

    @Test func logoutDuringSystemVerificationPreventsSubmissionAndDiscardsCandidate() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false }
        let record = RegistrationRecord()
        let flow = try registration(record: record)
        await #expect(throws: CancellationError.self) {
            try await flow.register(createCredential: { _ in
                let data = try await record.create()
                await record.deactivate()
                return data
            }, discardCredential: { _ in await record.discard() })
        }
        #expect(server.requests("finishRegister").isEmpty)
        #expect(await record.discarded == 1)
    }

    @Test func malformedReceiptKeepsKeyAndIdentifiesUnconfirmedField() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false; $0.missingFinishOwner = true }
        let record = RegistrationRecord()
        let flow = try registration(record: record)
        await #expect {
            try await flow.register(createCredential: { _ in try await record.create() },
                                    discardCredential: { _ in await record.discard() })
        } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.code == .unconfirmed && failure.recovery == .checkResult && failure.fieldPath == ["datas", "result"]
        }
        #expect(await record.discarded == 0)
        #expect(server.requests("finishRegister").count == 1)
    }

    @Test func lostFinishResponseKeepsKeyAndNeverAutomaticallyCreatesAnotherDevice() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false; $0.disconnectOnFinish = true }
        let record = RegistrationRecord()
        let flow = try registration(record: record)
        for _ in 0..<2 {
            await #expect {
                try await flow.register(createCredential: { _ in try await record.create() },
                    discardCredential: { _ in await record.discard() })
            } throws: { ($0 as? WUSTFailure)?.code == .unconfirmed }
        }
        #expect(await record.created == 1)
        #expect(await record.discarded == 0)
        #expect(server.requests("finishRegister").count == 1)
    }

    @Test func staleChallengeUnsupportedMethodAndExpiredSessionNeverCreateAKey() async throws {
        let server = RegistrationServer.shared
        server.reset()
        let flow = try registration()
        guard case .verificationRequired(let challenge) = try await flow.register(createCredential: { _ in Data() }) else { return }
        await #expect {
            try await flow.sendVerificationCode(method: .phone, challengeID: UUID())
        } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
        await #expect {
            try await flow.submitVerification(method: .otp, code: "123456", challengeID: challenge.id)
        } throws: { ($0 as? WUSTFailure)?.code == .unavailableMethod }
        #expect(server.requests("getSign").isEmpty)
        server.reset { $0.expired = true }
        let expired = try registration()
        await #expect {
            try await expired.register(createCredential: { _ in Issue.record("Expired session must not create a key"); return Data() })
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func passwordVerificationEncryptsPasswordAndReturnsCaptchaImage() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.methods = "password" }
        let flow = try registration()
        guard case .verificationRequired(let challenge) = try await flow.register(createCredential: { _ in Data() }) else { return }
        #expect(try await flow.fetchPasswordCaptcha(challengeID: challenge.id) == Data([137, 80, 78, 71]))
        try await flow.submitVerification(method: .password, code: "1234", password: "synthetic-password", challengeID: challenge.id)
        let request = try #require(server.requests("recheckUserInfo").last)
        let requestBody = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
        #expect(body["password"] as? String != "synthetic-password")
        #expect((body["password"] as? String).flatMap { Data(base64Encoded: $0) }?.isEmpty == false)
        #expect(body["reauthType"] as? String == "password")
    }

    @Test func factoryReusesAccountScopedOTPAndLogoutInvalidatesCompletedFlow() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.methods = "otp" }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RegistrationProtocol.self]
        let store = InMemoryOTPSecretStore()
        let secret = try OTPSecret(seed: Data("registration-synthetic-seed".utf8))
        try store.save(secret, account: "test-account", host: "auth.wust.edu.cn")
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config, allowsIPv6: true, otpSecretStore: store)
        let cookie = try #require(HTTPCookie(properties: [.domain: "bkjx.wust.edu.cn", .path: "/jsxsd",
            .name: "JSESSIONID", .value: "synthetic-teaching", .secure: "TRUE"]))
        _ = try await client.adoptUndergraduateWebSession([cookie])
        let removal = try await client.makePasskeyRemoval(applicationName: "FiveEggs")
        await #expect {
            try await removal.register(createCredential: { _ in
                Issue.record("The public removal factory must forbid registration")
                return Data()
            })
        } throws: { ($0 as? WUSTFailure)?.code == .input }
        #expect(server.requests("startRegister").isEmpty)
        #expect(server.requests("finishRegister").isEmpty)
        let flow = try await client.makePasskeyRegistration()
        guard case .registered = try await flow.register(createCredential: { _ in try RegistrationServer.credential() }) else {
            Issue.record("The factory should use this account's confirmed OTP"); return
        }
        let verification = try #require(server.requests("recheckUserInfo").last?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: verification) as? [String: Any])
        let date = try #require(AuthServerReAuthService.parseServerTime("2026-12-04 13:16:49", now: Date()))
        #expect(body["captcha"] as? String == (try secret.code(at: date)))
        try await client.logout()
        await #expect(throws: CancellationError.self) {
            try await removal.remove(binding: AuthServerPasskeyBinding(userID: "handle", deviceID: "saved-device"))
        }
        await #expect(throws: CancellationError.self) {
            try await flow.register(createCredential: { _ in Issue.record("Logout must prevent a new credential"); return Data() })
        }
    }

    @Test func explicitRejectionDiscardsCandidateAndManualWrongCodeKeepsChallenge() async throws {
        let server = RegistrationServer.shared
        server.reset { $0.needsVerification = false; $0.finishCode = "DEVICE_REJECTED" }
        let record = RegistrationRecord()
        let rejected = try registration(record: record)
        await #expect {
            try await rejected.register(createCredential: { _ in try await record.create() }, discardCredential: { _ in await record.discard() })
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        #expect(await record.discarded == 1)

        server.reset { $0.needsVerification = false; $0.finishStatus = 401 }
        let expired = try registration(record: record)
        await #expect {
            try await expired.register(createCredential: { _ in try await record.create() }, discardCredential: { _ in await record.discard() })
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        #expect(await record.discarded == 2)

        server.reset { $0.verifyCode = "BAD_CODE" }
        let flow = try registration()
        guard case .verificationRequired(let challenge) = try await flow.register(createCredential: { _ in Data() }) else { return }
        await #expect {
            try await flow.submitVerification(method: .phone, code: "000000", challengeID: challenge.id)
        } throws: { ($0 as? WUSTFailure)?.code == .denied }
        #expect(await flow.pendingChallenge?.id == challenge.id)
        #expect(server.requests("startRegister").isEmpty)
    }

    @Test func cancellationBeforeRegistrationDoesNotTouchTheSchool() async throws {
        let server = RegistrationServer.shared
        server.reset()
        let flow = try registration()
        await flow.cancel()
        await #expect(throws: CancellationError.self) {
            try await flow.register(createCredential: { _ in Issue.record("Cancelled flow must not create credentials"); return Data() })
        }
        #expect(server.requests("index.html").isEmpty)
    }
}
