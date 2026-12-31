import Foundation
import Testing
@testable import WUSTFoundation

@Test func otpBindingSendAcceptsNumericAndStringStatusCodes() throws {
    for response in [#"{"errCode":1,"data":120}"#, #"{"errCode":"1","data":"120"}"#] {
        let receipt = try AuthServerReAuthService.parseOTPBindingSendResponse(Data(response.utf8))
        #expect(receipt.resendAfterSeconds == 120)
    }
    #expect(throws: AuthServerReAuthService.OTPBindingError.sendFailed("0")) {
        try AuthServerReAuthService.parseOTPBindingSendResponse(Data(#"{"errCode":"0"}"#.utf8))
    }
    // Shape observed from an anonymous (unauthenticated) probe of the real endpoint: errCode is a
    // string, the failure is reported through it, and `data` then carries a redirect URL.
    #expect(throws: AuthServerReAuthService.OTPBindingError.sendFailed("206302")) {
        try AuthServerReAuthService.parseOTPBindingSendResponse(Data(#"{"data":"https://auth.wust.edu.cn/authserver/login","errCode":"206302","success":false}"#.utf8))
    }
    #expect {
        try AuthServerReAuthService.parseOTPBindingSendResponse(Data(#"{"errCode":true}"#.utf8))
    } throws: { ($0 as? WUSTFailure)?.code == .type }
}

/// Compact synthetic chain for password → reAuth → SMS → CAS follow-up. Nothing contacts the
/// school or sends an SMS. Clients use `allowsIPv6: true` to avoid the IPv4 loopback listener.
private final class ReAuthServer: @unchecked Sendable {
    static let shared = ReAuthServer()
    let lock = NSLock()
    struct Scenario {
        var submitCode = "success"
        var submitRedirect: String?
        var followUpNeedsReAuth = false
        /// When > 0, the first N reAuthSubmit answers are "reAuth_failed", then `submitCode`.
        var rejectedSubmits = 0
        var submittedOTPCodes: [String] = []
        var sendResponse = #"{"res":"success","codeTime":60,"mobile":"138****0000"}"#
        var otpOnly = false
        var passwordNeedsReAuth = true
        var requests: [String] = []   // "METHOD path"
        var bodies: [String: [String: String]] = [:]
    }
    var scenario = Scenario()
    func reset() { lock.lock(); scenario = Scenario(); lock.unlock() }
    func setSubmitRedirect(_ location: String, followUpNeedsReAuth: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        scenario.submitRedirect = location; scenario.followUpNeedsReAuth = followUpNeedsReAuth
    }
    func offerOTPOnly() { lock.lock(); scenario.otpOnly = true; lock.unlock() }
    func setSubmitCode(_ code: String) { lock.lock(); scenario.submitCode = code; lock.unlock() }
    func rejectFirstSubmits(_ count: Int) { lock.lock(); scenario.rejectedSubmits = count; lock.unlock() }
    func submittedOTPCodes() -> [String] { lock.lock(); defer { lock.unlock() }; return scenario.submittedOTPCodes }
    func requests() -> [String] { lock.lock(); defer { lock.unlock() }; return scenario.requests }
    func body(_ path: String) -> [String: String]? { lock.lock(); defer { lock.unlock() }; return scenario.bodies[path] }

    static let service = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
    static let view = URL(string: "https://auth.wust.edu.cn/authserver/reAuthCheck/reAuthLoginView.do?isMultifactor=true&service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F")!
    static let loginURL = URL(string: "https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F")!

    /// Structure of the public reAuthLoginView page with fictional values (id 100000000000).
    static let page = """
    <html><head><script>
    var reAuthParams = {
      "isSleepAccount":"1", "reAuthType":"4", "isMultifactor":"true", "ipAnomaly":0,
      "service":"https:\\/\\/bkjx.wust.edu.cn\\/jsxsd\\/", "reAuthUserId":"100000000000",
      "pwdEncryptSalt":"0000000000000000" };
    </script></head><body>
    <div class="reauth-tab-item" data-type="4" data-name="企业微信验证码"></div>
    <div class="reauth-tab-item" data-type="10" data-name="安全令牌OTP"></div>
    <a class="reauth-tab-more-item" id="3" data-name="短信验证码"></a>
    <input id="username" name="username" value="李四 138****0000" disabled>
    <input id="dynamicCode" name="dynamicCode"><button onclick="sendDynamicCodeByPhone(this)">获取验证码</button>
    </body></html>
    """
    static let loginForm = """
    <form id="pwdFromId" action="/authserver/login" method="post">
    <input id="pwdEncryptSalt" type="hidden" value="0123456789abcdef">
    <input name="execution" type="hidden" value="fixture-execution">
    <input name="_eventId" type="hidden" value="submit"></form>
    """
}

private final class ReAuthProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count == 0 { break }
                guard count > 0 else { client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeRawData)); return }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        let server = ReAuthServer.shared
        guard let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        server.lock.lock()
        let scenario = server.scenario
        server.scenario.requests.append("\(request.httpMethod ?? "GET") \(url.path)")
        if let body = captured.httpBody, !body.isEmpty {
            var components = URLComponents(); components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            let fields = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            server.scenario.bodies[url.path] = fields
            if url.path == "/authserver/reAuthCheck/reAuthSubmit.do", let otp = fields["otpCode"], !otp.isEmpty {
                server.scenario.submittedOTPCodes.append(otp)
            }
        }
        server.lock.unlock()

        var finalURL = url
        var status = 200
        var data = Data()
        var headers: [String: String]? = nil
        switch (url.path, request.httpMethod) {
        case ("/authserver/login", "GET"):
            // The CAS follow-up is the GET whose Referer is the reAuth view (per reAuth.js).
            if request.value(forHTTPHeaderField: "Referer")?.contains("reAuthLoginView.do") == true {
                // CAS follow-up after an accepted reAuthSubmit: land on the original service.
                let service = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "service" }?.value
                finalURL = URL(string: service ?? ReAuthServer.service.absoluteString)!
                data = Data("<html>jsxsd landing</html>".utf8)
                headers = ["Set-Cookie": "JSESSIONID=synthetic-mfa-session; Domain=bkjx.wust.edu.cn; Path=/jsxsd/"]
                if scenario.followUpNeedsReAuth {
                    finalURL = ReAuthServer.view
                    data = Data(ReAuthServer.page.utf8)
                    headers = nil
                }
            } else { data = Data(ReAuthServer.loginForm.utf8) }
        case ("/authserver/login", "POST"):
            finalURL = ReAuthServer.view
            let otpPage = ReAuthServer.page.split(separator: "\n").filter {
                !$0.contains("企业微信验证码") && !$0.contains("短信验证码")
            }.joined(separator: "\n").replacingOccurrences(of: #""reAuthType":"4""#, with: #""reAuthType":"10""#)
            data = Data((scenario.otpOnly ? otpPage : ReAuthServer.page).utf8)
        case ("/authserver/common/openSliderCaptcha.htl", _):
            let challenge = try! SliderCaptchaTests.challenge()
            data = try! JSONSerialization.data(withJSONObject: ["bigImage": challenge.bigImage, "smallImage": challenge.smallImage,
                "tagWidth": challenge.tagWidth, "yHeight": challenge.yHeight])
        case ("/authserver/common/verifySliderCaptcha.htl", _): data = Data(#"{"errorCode":1}"#.utf8)
        case ("/authserver/reAuthCheck/changeReAuthType.do", _):
            // Echo the requested method, as the school does. OTP answers carry the server clock.
            let requested = server.body("/authserver/reAuthCheck/changeReAuthType.do")?["reAuthType"] ?? "3"
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"; formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
            let systemTime = requested == "10" ? ",\"systemTime\":\"\(formatter.string(from: Date()))\"" : ""
            data = Data("{\"code\":1,\"data\":{\"reAuthType\":\"\(requested)\"\(systemTime)}}".utf8)
        case ("/authserver/dynamicCode/getDynamicCodeByReauth.do", _): data = Data(scenario.sendResponse.utf8)
        case ("/authserver/reAuthCheck/reAuthSubmit.do", _):
            server.lock.lock()
            let rejected = server.scenario.rejectedSubmits > 0
            if rejected { server.scenario.rejectedSubmits -= 1 }
            server.lock.unlock()
            data = Data("{\"code\":\"\(rejected ? "reAuth_failed" : scenario.submitCode)\"}".utf8)
            if let location = scenario.submitRedirect {
                status = 302; headers = ["Location": location]; data = Data()
            }
        default:
            if let (response, body, _) = try? LoginTestServer.shared.response(captured), response.url?.host == url.host {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            } else { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)) }
            return
        }
        let response = HTTPURLResponse(url: finalURL, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class DelayRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TimeInterval] = []
    func append(_ value: TimeInterval) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return stored }
}

private func reAuthClient() throws -> WUSTLoginClient {
    ReAuthServer.shared.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ReAuthProtocol.self]
    // Synthetic URLProtocol responses carry no main-document URL, so the default accept policy
    // would drop the teaching Set-Cookie; accept all for this fixture only.
    configuration.httpCookieAcceptPolicy = .always
    return try WUSTLoginClient(username: "100000000000", sessionConfiguration: configuration, allowsIPv6: true)
}

/// Drives the password login until the server demands secondary verification.
private func reachChallenge(_ client: WUSTLoginClient) async throws -> AuthServerReAuthChallenge {
    do {
        _ = try await client.loginWithAuthServer(password: "synthetic-password", maxSliderAttempts: 1)
    } catch let failure as WUSTFailure where failure.code == .codeRequired {
        return try #require(await client.pendingReAuthChallenge)
    }
    throw URLError(.badServerResponse)
}

@Suite(.serialized)
struct AuthServerReAuthTests {
    init() { ReAuthServer.shared.reset() }

    @Test func pageIsRecognisedAndKeepsTheCallersTarget() throws {
        #expect(AuthServerReAuthService.isMultifactorView(ReAuthServer.view))
        // Only the real server navigation counts; the login page with the same flag does not.
        #expect(!AuthServerReAuthService.isMultifactorView(URL(string: "https://auth.wust.edu.cn/authserver/login?isMultifactor=true")!))
        #expect(!AuthServerReAuthService.isMultifactorView(URL(string: "https://auth.wust.edu.cn.evil.invalid/authserver/reAuthCheck/reAuthLoginView.do?isMultifactor=true")!))
        let challenge = try AuthServerReAuthService.challenge(from: Data(ReAuthServer.page.utf8), url: ReAuthServer.view)
        #expect(challenge.service == ReAuthServer.service)
        #expect(challenge.currentMethod == .weCom)
        #expect(challenge.availableMethods == [.weCom, .otp, .sms])
        #expect(challenge.accountHint == "李四 138****0000")
        // A page naming another service cannot redirect the caller's target.
        let swapped = ReAuthServer.page.replacingOccurrences(of: "bkjx.wust.edu.cn", with: "evil.invalid")
        #expect(throws: AuthServerLoginError.invalidForm) {
            _ = try AuthServerPasswordResponse.resolve(data: Data(swapped.utf8),
                response: HTTPURLResponse(url: ReAuthServer.view, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                loginURL: ReAuthServer.loginURL, service: ReAuthServer.service)
        }
    }

    @Test func sendAndSubmitMatchThePublicScriptThenResumeTheOriginalLogin() async throws {
        let client = try reAuthClient()
        ReAuthServer.shared.setSubmitCode("success")
        let challenge = try await reachChallenge(client)
        #expect(await client.pendingReAuthChallenge == challenge)
        let sending = try await client.sendReAuthSMSCode()
        guard case .sent(let receipt) = sending else { Issue.record("Expected a sent receipt"); return }
        #expect(receipt.resendAfterSeconds == 60)
        // The page opened on WeCom: the server switched to SMS before sending.
        #expect(await client.pendingReAuthChallenge?.currentMethod == .sms)
        let paths = ReAuthServer.shared.requests()
        #expect(paths.suffix(2) == ["POST /authserver/reAuthCheck/changeReAuthType.do", "POST /authserver/dynamicCode/getDynamicCodeByReauth.do"])
        #expect(ReAuthServer.shared.body("/authserver/reAuthCheck/changeReAuthType.do") == ["isMultifactor": "true", "reAuthType": "3", "service": "https://bkjx.wust.edu.cn/jsxsd/"])
        #expect(ReAuthServer.shared.body("/authserver/dynamicCode/getDynamicCodeByReauth.do") == ["userName": "100000000000", "authCodeTypeName": "reAuthDynamicCodeType"])
        // An accepted submit continues the *original* login: CAS follow-up, then the regular
        // business-session validation. Synthetic URLProtocol cookies are not stored on this
        // toolchain, so validation stops at its first cookie read; the request chain below is
        // the observable contract. (Real-network acceptance was verified manually.)
        do {
            _ = try await client.submitReAuthCode("123456")
            Issue.record("Synthetic fixture cannot store teaching cookies; expected the cookie check")
        } catch let failure as WUSTFailure { #expect(failure.code == .incomplete) }
        let after = ReAuthServer.shared.requests()
        #expect(after.contains("POST /authserver/reAuthCheck/reAuthSubmit.do"))
        let submitIndex = after.firstIndex(of: "POST /authserver/reAuthCheck/reAuthSubmit.do")!
        #expect(after.lastIndex(of: "GET /authserver/login")! > submitIndex)
        let expected = ["service": "https://bkjx.wust.edu.cn/jsxsd/", "reAuthType": "3", "isMultifactor": "true",
                        "password": "", "dynamicCode": "123456", "uuid": "", "answer1": "", "answer2": "", "otpCode": "", "skipTmpReAuth": "false"]
        #expect(ReAuthServer.shared.body("/authserver/reAuthCheck/reAuthSubmit.do") == expected)
    }

    @Test func trustDeviceIsExplicitForEachSubmission() async throws {
        for trust in [false, true] {
            ReAuthServer.shared.reset()
            let client = try reAuthClient()
            _ = try await reachChallenge(client)
            ReAuthServer.shared.setSubmitCode("reAuth_failed")
            do { _ = try await client.submitReAuthCode("123456", trustDevice: trust) }
            catch let failure as WUSTFailure { #expect(failure.code == .wrongCode) }
            #expect(ReAuthServer.shared.body("/authserver/reAuthCheck/reAuthSubmit.do")?["skipTmpReAuth"] == (trust ? "true" : "false"))
        }
    }

    @Test func fingerprintIsStableAndIsolatedAcrossClientSessions() throws {
        let identifier = "0123456789abcdef0123456789abcdef"
        let config = URLSessionConfiguration.ephemeral
        let first = WUSTLoginClient.makeSession(configuration: config, deviceIdentifier: identifier)
        let second = WUSTLoginClient.makeSession(configuration: config, deviceIdentifier: identifier)
        defer { first.invalidateAndCancel(); second.invalidateAndCancel() }
        let url = URL(string: "https://auth.wust.edu.cn/")!
        #expect(first.configuration.httpCookieStorage?.cookies(for: url)?.first(where: {
            $0.name == "MULTIFACTOR_BROWSER_FINGERPRINT"
        })?.value == identifier)
        first.configuration.httpCookieStorage?.removeCookies(since: .distantPast)
        #expect(second.configuration.httpCookieStorage?.cookies(for: url)?.first(where: {
            $0.name == "MULTIFACTOR_BROWSER_FINGERPRINT"
        })?.value == identifier)
    }

    @Test func automaticOTPReportsKeychainReadFailureInsteadOfMissingSecret() async throws {
        struct LockedStore: OTPSecretStore {
            func load(account: String, host: String) throws -> OTPSecret? {
                throw OTPSecretStoreError.keychain(-25308)
            }
            func save(_ secret: OTPSecret, account: String, host: String) throws {}
            func delete(account: String, host: String) throws {}
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        let client = try WUSTLoginClient(username: "100000000000", sessionConfiguration: configuration,
                                         allowsIPv6: true, otpSecretStore: LockedStore())
        await #expect {
            _ = try await client.loginWithAuthServer(password: "synthetic-password", maxSliderAttempts: 1)
        } throws: { ($0 as? WUSTFailure)?.code == .storageUnavailable }
        #expect(await client.automaticReAuthFailure?.stage == .secretRead)
        #expect(await client.automaticReAuthFailure?.errorCode == -25308)
        #expect(await client.pendingReAuthChallenge != nil)
        #expect(ReAuthServer.shared.submittedOTPCodes().isEmpty)
    }

    @Test func automaticOTPReportsMissingSecretAndClearsReasonOnCancellation() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        let client = try WUSTLoginClient(username: "100000000000", sessionConfiguration: configuration,
                                         allowsIPv6: true, otpSecretStore: InMemoryOTPSecretStore())
        _ = try await reachChallenge(client)
        #expect(await client.automaticReAuthFailure?.stage == .secretMissing)
        #expect(ReAuthServer.shared.submittedOTPCodes().isEmpty)
        await client.cancelReAuthLogin()
        #expect(await client.automaticReAuthFailure == nil)
    }

    @Test func automaticOTPRetriesAtMostThreeTimesWithinTwoSeconds() async throws {
        ReAuthServer.shared.reset()
        let store = InMemoryOTPSecretStore()
        let secret = try OTPSecret(seed: Data(repeating: 0x2a, count: 20))
        try store.save(secret, account: "100000000000", host: WUSTLoginClient.otpHost)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        configuration.httpCookieAcceptPolicy = .always
        let delays = DelayRecorder()
        let client = try WUSTLoginClient(username: "100000000000", sessionConfiguration: configuration, allowsIPv6: true,
                                         otpSecretStore: store, automaticOTPSleep: { duration in
            delays.append(duration)
        })
        // The school rejects the first two codes (clock skew of one step), accepts the third.
        ReAuthServer.shared.rejectFirstSubmits(2)
        do {
            _ = try await client.loginWithAuthServer(password: "synthetic-password", maxSliderAttempts: 1)
            Issue.record("Synthetic fixture cannot store teaching cookies; expected the cookie check")
        } catch let failure as WUSTFailure { #expect(failure.code == .incomplete) }
        // An accepted third code continued the original login (CAS follow-up) without a new password post.
        let paths = ReAuthServer.shared.requests()
        #expect(paths.filter { $0 == "POST /authserver/login" }.count == 1)
        #expect(paths.lastIndex(of: "GET /authserver/login")! > paths.lastIndex(of: "POST /authserver/reAuthCheck/reAuthSubmit.do")!)
        let codes = ReAuthServer.shared.submittedOTPCodes()
        #expect(codes.count == 3)
        #expect(Set(codes).count == 3)   // current, next and previous step: never the same code twice
        // Two pauses of one second each: three submissions within two seconds, not a burst.
        #expect(delays.values == [1, 1])
        #expect(await client.automaticReAuthFailure?.stage == .completeLogin)
    }

    @Test func automaticOTPStopsAfterThreeRejectionsAndKeepsTheChallengeForTheUser() async throws {
        ReAuthServer.shared.reset()
        let store = InMemoryOTPSecretStore()
        try store.save(try OTPSecret(seed: Data(repeating: 0x2a, count: 20)), account: "100000000000", host: WUSTLoginClient.otpHost)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        configuration.httpCookieAcceptPolicy = .always
        let client = try WUSTLoginClient(username: "100000000000", sessionConfiguration: configuration, allowsIPv6: true,
                                         otpSecretStore: store, automaticOTPSleep: { _ in })
        ReAuthServer.shared.rejectFirstSubmits(10)
        await #expect {
            _ = try await client.loginWithAuthServer(password: "synthetic-password", maxSliderAttempts: 1)
        } throws: { ($0 as? WUSTFailure)?.code == .wrongCode }
        #expect(ReAuthServer.shared.submittedOTPCodes().count == 3)
        #expect(await client.automaticReAuthFailure?.stage == .rejected)
        // The challenge is still pending so the App can show SMS / WeCom or a typed code.
        #expect(await client.pendingReAuthChallenge != nil)
        #expect(ReAuthServer.shared.requests().filter { $0 == "GET /authserver/login" }.count == 1)
    }

    @Test func wrongCodeStaysPendingAndCancellationDoesNotReviveTheLogin() async throws {
        let client = try reAuthClient()
        ReAuthServer.shared.setSubmitCode("reAuth_failed")
        _ = try await reachChallenge(client)
        _ = try await client.sendReAuthSMSCode()
        // reAuth_failed: same challenge stays pending so the App can retry.
        await #expect {
            _ = try await client.submitReAuthCode("000000")
        } throws: { ($0 as? WUSTFailure)?.code == .wrongCode }
        #expect(await client.pendingReAuthChallenge != nil)
        #expect(ReAuthServer.shared.requests().filter { $0 == "GET /authserver/login" }.count == 1)
        // Cancellation discards the session; a later submit cannot resume, let alone authenticate.
        await client.cancelReAuthLogin()
        #expect(await client.pendingReAuthChallenge == nil)
        await #expect {
            _ = try await client.submitReAuthCode("123456")
        } throws: { ($0 as? WUSTFailure)?.code == .challengeExpired }
        #expect(!isAuthenticated(try await client.ensureSession()))
        // Logout clears it the same way.
        _ = try await reachChallenge(client)
        try await client.logout()
        #expect(await client.pendingReAuthChallenge == nil)
    }

    @Test func automaticOTPOnlyExchangesTicketsAfterPortalVerification() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let store = InMemoryOTPSecretStore()
        try store.save(OTPSecret(seed: Data(repeating: 0x2a, count: 20)), account: "100000000000", host: WUSTLoginClient.otpHost)
        let client = try WUSTLoginClient(username: "100000000000", sessionConfiguration: configuration,
            allowsIPv6: true, otpSecretStore: store)
        let template = try AuthServerReAuthService.challenge(from: Data(ReAuthServer.page.utf8), url: ReAuthServer.view)
        let challenge = AuthServerReAuthChallenge(service: SchoolLoginDestination.campusShuttle.serviceURL,
            isMultifactor: true, availableMethods: template.availableMethods, currentMethod: .otp,
            accountHint: nil, reason: .multifactor, userID: template.userID)
        await #expect(throws: UndergraduateAuthServiceError.teachingCookieNotReceived) {
            try await client.finishCredentialLogin(.reAuthRequired(challenge), using: session, destination: .campusShuttle)
        }
        let requests = ReAuthServer.shared.requests()
        #expect(requests.filter { $0 == "GET /authserver/login" }.count == 2)
        #expect(!requests.contains("POST /authserver/login"))
        #expect(ReAuthServer.shared.submittedOTPCodes().count == 1)
        #expect(await client.automaticReAuthFailure?.stage == .completeLogin)
        await client.cancelReAuthLogin()
        #expect(await client.pendingReAuthChallenge == nil)
    }

    @Test func otpSubmitRedirectContinuesCASWithoutResubmittingTheCode() async throws {
        let client = try reAuthClient()
        _ = try await reachChallenge(client)
        _ = try await client.selectOTPMethod()
        let challenge = try #require(await client.pendingReAuthChallenge)
        ReAuthServer.shared.setSubmitRedirect("/authserver/login")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let outcome = try await AuthServerReAuthService().submit("123456", for: challenge, using: session)
        #expect(outcome == .verified)
        #expect(ReAuthServer.shared.submittedOTPCodes() == ["123456"])
        #expect(ReAuthServer.shared.requests().last == "GET /authserver/login")
    }

    @Test func submitRedirectDoesNotAcceptAnUnfinishedLogin() async throws {
        let client = try reAuthClient()
        let challenge = try await reachChallenge(client)
        ReAuthServer.shared.setSubmitRedirect("/authserver/login", followUpNeedsReAuth: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReAuthProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        await #expect {
            try await AuthServerReAuthService().submit("123456", for: challenge, using: session)
        } throws: { ($0 as? WUSTFailure)?.code == .challengeExpired }
        #expect(ReAuthServer.shared.requests().filter { $0 == "POST /authserver/reAuthCheck/reAuthSubmit.do" }.count == 1)
    }

    @Test func submitRedirectOnlyRecognisesTheOriginalServiceOrOfficialLogin() throws {
        let challenge = try AuthServerReAuthService.challenge(from: Data(ReAuthServer.page.utf8), url: ReAuthServer.view)
        let source = URL(string: "https://auth.wust.edu.cn" + AuthServerReAuthService.submitPath)!
        for target in ["/authserver/login", "/lyuapServer/login", ReAuthServer.service.absoluteString + "?ticket=synthetic"] {
            let response = HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            #expect(try AuthServerReAuthService.isSubmitContinuation(response, for: challenge))
        }
        for target in ["http://auth.wust.edu.cn/authserver/login", "https://other.invalid/", "https://auth.wust.edu.cn:8000/authserver/login", "https://user:pass@auth.wust.edu.cn/authserver/login", "https://bkjx.wust.edu.cn/other"] {
            let response = HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            #expect {
                try AuthServerReAuthService.isSubmitContinuation(response, for: challenge)
            } throws: { ($0 as? WUSTFailure)?.code == .redirect }
        }
        let expired = HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: ["Location": ReAuthServer.view.absoluteString])!
        #expect(throws: AuthServerReAuthError.challengeExpired) {
            try AuthServerReAuthService.isSubmitContinuation(expired, for: challenge)
        }
    }

    @Test func P0ReliabilityManualOTP() async throws {
        let client = try reAuthClient()
        ReAuthServer.shared.offerOTPOnly()
        let outcome = try await client.login(password: "synthetic-password", maxSliderAttempts: 1)
        guard case .codeRequired(let challenge) = outcome else { Issue.record("Missing challenge"); return }
        #expect(challenge.methods == [.otp])
        ReAuthServer.shared.rejectFirstSubmits(1)
        for expected in [WUSTErrorCode.wrongCode, .incomplete] {
            // The simulated teaching landing does not install a cookie. Never claim sign-in.
            do {
                _ = try await client.submitCode("123456", method: .otp, for: challenge)
                Issue.record("Missing cookie accepted")
            } catch let failure as WUSTFailure {
                #expect(failure.code == expected)
            }
        }
        #expect(ReAuthServer.shared.submittedOTPCodes() == ["123456", "123456"])
        #expect(!ReAuthServer.shared.requests().contains { $0.contains("getDynamicCode") })
        #expect(ReAuthServer.shared.requests().filter { $0 == "POST /authserver/login" }.count == 1)
    }

    @Test func unauthorisedAndMalformedAnswersFailClosed() async throws {
        // reAuth_unauthorized: the server forgot the challenge; it is dropped for restart.
        let client = try reAuthClient()
        ReAuthServer.shared.setSubmitCode("reAuth_unauthorized")
        _ = try await reachChallenge(client)
        _ = try await client.sendReAuthSMSCode()
        await #expect {
            _ = try await client.submitReAuthCode("123456")
        } throws: { ($0 as? WUSTFailure)?.code == .challengeExpired }
        #expect(await client.pendingReAuthChallenge == nil)
        #expect(ReAuthServer.shared.requests().filter { $0 == "GET /authserver/login" }.count == 1)
        // Empty / malformed answers are never acceptance.
        let malformed: [(String, WUSTErrorCode)] = [
            ("{}", .missing), (#"{"code":""}"#, .format), (#"{"msg":"ok"}"#, .missing),
            (#"{"code":1}"#, .type), (#"{"code":null}"#, .null), ("not json", .format), ("  ", .empty)
        ]
        for (body, expected) in malformed {
            #expect { try AuthServerReAuthService.submitAnswerCode(Data(body.utf8)) } throws: { ($0 as? WUSTFailure)?.code == expected }
        }
    }
}

@Test func reAuthPageDecodesAdjacentUnicodeEscapes() throws {
    let html = #"""
        <script>var reAuthParams = {"reAuthUserId":"user\uD83D\uDE00\u4E2D", "service":"https:\/\/example.invalid\/"};</script>
        """#
    let page = try AuthServerReAuthPageParser.parse(html: html)
    #expect(page.userID == "user😀中")
    #expect(page.service == "https://example.invalid/")
}
