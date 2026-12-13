import Foundation
import Testing
@testable import WUSTFoundation

struct ZhihuishuClientTests {
    @Test func automaticVerificationFeedsExistingConfirmedLoginFlow() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.client.loginAutomatically(password: "synthetic-password", hasAcceptedTerms: true,
            verificationProvider: { .init(validation: "synthetic-official-result") })
        #expect(fixture.requests().map { $0.url!.path } == [
            "/zhsuser/certify/getAllSchool", "/zhsuser/login/code", "/login", "/zhsuser/login/isLogin"])
    }

    @Test func automaticVerificationFailureNeverSubmitsPassword() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await fixture.client.loginAutomatically(password: "synthetic-password", hasAcceptedTerms: true,
                verificationProvider: { throw ZhihuishuLoginError.additionalVerificationRequired })
        }
        #expect(fixture.requests().isEmpty)
        // Failed verification releases the operation lock so an explicit later attempt is possible.
        try await fixture.client.loginAutomatically(password: "synthetic-password", hasAcceptedTerms: true,
            verificationProvider: { .init(validation: "synthetic-official-result") })
    }

    @Test func automaticLoginChecksConsentBeforeStartingVerification() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.termsNotAccepted) {
            try await fixture.client.loginAutomatically(password: "synthetic-password", hasAcceptedTerms: false,
                verificationProvider: { Issue.record("Verification must not start without consent"); throw CancellationError() })
        }
        #expect(fixture.requests().isEmpty)
    }

    @Test func logoutDuringAutomaticVerificationPreventsCredentialSubmission() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let client = fixture.client
        await #expect(throws: CancellationError.self) {
            try await client.loginAutomatically(password: "synthetic-password", hasAcceptedTerms: true,
                verificationProvider: {
                    await client.logout()
                    return .init(validation: "synthetic-obsolete-result")
                })
        }
        #expect(fixture.requests().isEmpty)
    }

    @Test func silentRestoreConfirmsStatusWithoutSubmittingCredentials() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let cookie = try #require(HTTPCookie(properties: [.name: "synthetic-session", .value: "synthetic-token",
            .domain: ".zhihuishu.com", .path: "/", .secure: "TRUE"]))
        let snapshot = ZhihuishuSessionSnapshot(studentID: "synthetic-student", cookies: [.init(cookie)])
        let encoded = try JSONEncoder().encode(snapshot)
        #expect(try await fixture.client.restoreSession(JSONDecoder().decode(ZhihuishuSessionSnapshot.self, from: encoded)))
        #expect(fixture.requests().map { $0.url!.path } == ["/zhsuser/login/isLogin"])
        let exported = try await fixture.client.sessionSnapshot()
        #expect(exported.studentID == "synthetic-student")
        #expect(exported.cookies.contains { $0.name == "synthetic-session" })
    }

    @Test func staleSessionIsNotReportedAsLoggedIn() async throws {
        let fixture = try Fixture(signedIn: false)
        defer { fixture.close() }
        let cookie = try #require(HTTPCookie(properties: [.name: "synthetic-session", .value: "synthetic",
            .domain: ".zhihuishu.com", .path: "/"]))
        let snapshot = ZhihuishuSessionSnapshot(studentID: "synthetic-student", cookies: [.init(cookie)])
        #expect(try await !fixture.client.restoreSession(snapshot))
        #expect(fixture.requests().count == 1)
    }

    @Test func wrongAccountExpiredAndForeignCookiesCannotRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.invalidInput) {
            try await fixture.client.restoreSession(.init(studentID: "another-account", cookies: []))
        }
        let expired = try #require(HTTPCookie(properties: [.name: "old", .value: "synthetic",
            .domain: ".zhihuishu.com", .path: "/", .expires: Date().addingTimeInterval(-60)]))
        let foreign = try #require(HTTPCookie(properties: [.name: "foreign", .value: "synthetic",
            .domain: ".zhihuishu.com.attacker.test", .path: "/"]))
        #expect(try await !fixture.client.restoreSession(.init(studentID: "synthetic-student", cookies: [.init(expired), .init(foreign)])))
        #expect(fixture.requests().isEmpty)
    }

    @Test func encryptionMatchesTheOfficialAESCBCTestVector() throws {
        #expect(try ZhihuishuClient.encrypt(Data("hello".utf8)) == "4O8U/h7g7kjBGUGzUZRjZw==")
    }

    @Test func nativeLoginRequiresBothPassportAndActualSessionConfirmation() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let result = ZhihuishuCaptchaResult(validation: "synthetic-human-validation")
        try await fixture.client.login(password: "synthetic-password", verification: result, hasAcceptedTerms: true)
        #expect(fixture.requests().map { $0.url!.path } == [
            "/zhsuser/certify/getAllSchool", "/zhsuser/login/code", "/login", "/zhsuser/login/isLogin"])
        let request = try #require(fixture.requests().first { $0.url?.path == "/zhsuser/login/code" })
        let encrypted = try JSONDecoder().decode(String.self, from: #require(request.httpBody))
        #expect(!encrypted.contains("synthetic-password"))
        #expect(Data(base64Encoded: encrypted) != nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json;charset=UTF-8")
        let passport = try #require(fixture.requests().first { $0.url?.host == "passport.zhihuishu.com" })
        #expect(URLComponents(url: passport.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pwd" }?.value == "synthetic-once-password")
        await #expect(throws: ZhihuishuLoginError.verificationExpired) {
            try await fixture.client.login(password: "synthetic-password", verification: result, hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 4)
    }

    @Test func consentAndFreshHumanVerificationAreRequiredBeforeAnyRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.termsNotAccepted) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: false)
        }
        await #expect(throws: ZhihuishuLoginError.verificationExpired) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic", createdAt: Date().addingTimeInterval(-121)), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().isEmpty)
    }

    @Test(arguments: [-3, -4])
    func credentialErrorsNeverRequestPassport(_ status: Int) async throws {
        let fixture = try Fixture(status: status)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.invalidCredentials) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 2)
    }

    @Test(arguments: [-5, -7, -13])
    func additionalAccountStepsRemainExplicit(_ status: Int) async throws {
        let fixture = try Fixture(status: status)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 2)
    }

    @Test func HTTP200AndSuccessfulPasswordResponseDoNotProveLogin() async throws {
        let fixture = try Fixture(signedIn: false)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 4)
    }

    @Test func cancellationAndUnknownSchoolsPreventCredentialSubmission() async throws {
        let fixture = try Fixture(schoolAvailable: false)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.schoolUnavailable) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 1)
        let task = Task {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.requests().count == 1)
    }
}

private struct Fixture {
    let id = UUID().uuidString
    let client: ZhihuishuClient
    init(status: Int = 1, signedIn: Bool = true, schoolAvailable: Bool = true) throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ZhihuishuProtocol.self]
        config.httpAdditionalHeaders = ["X-Zhihuishu-Test": id]
        ZhihuishuProtocol.register(id, status: status, signedIn: signedIn, schoolAvailable: schoolAvailable)
        client = try ZhihuishuClient(studentID: "synthetic-student", sessionConfiguration: config)
    }
    func requests() -> [URLRequest] { ZhihuishuProtocol.requests(id) }
    func close() { ZhihuishuProtocol.remove(id) }
}

private final class ZhihuishuProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        let status: Int; let signedIn: Bool; let schoolAvailable: Bool
        var requests: [URLRequest] = []
    }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var states: [String: State] = [:]
    static func register(_ id: String, status: Int, signedIn: Bool, schoolAvailable: Bool) {
        lock.lock(); defer { lock.unlock() }
        states[id] = State(status: status, signedIn: signedIn, schoolAvailable: schoolAvailable)
    }
    static func requests(_ id: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }; return states[id]?.requests ?? []
    }
    static func remove(_ id: String) { lock.lock(); defer { lock.unlock() }; states[id] = nil }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let size = stream.read(&buffer, maxLength: buffer.count)
                if size <= 0 { break }; data.append(contentsOf: buffer.prefix(size))
            }
            request.httpBody = data
        }
        guard let (response, data) = Self.reply(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    private static func reply(_ request: URLRequest) -> (HTTPURLResponse, Data)? {
        lock.lock(); defer { lock.unlock() }
        guard let id = request.value(forHTTPHeaderField: "X-Zhihuishu-Test"), var state = states[id], let url = request.url else { return nil }
        state.requests.append(request); states[id] = state
        let object: [String: Any]
        switch url.path {
        case "/zhsuser/certify/getAllSchool": object = ["listSchool": state.schoolAvailable ? [["schoolId":843,"name":"武汉科技大学"]] : []]
        case "/zhsuser/login/code": object = state.status == 1 ? ["status":1,"rt":["pwd":"synthetic-once-password"]] : ["status":state.status,"rt":"synthetic-error-detail"]
        case "/login": object = [:]
        case "/zhsuser/login/isLogin": object = ["rt":state.signedIn]
        default: return nil
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return (response, data)
    }
}
