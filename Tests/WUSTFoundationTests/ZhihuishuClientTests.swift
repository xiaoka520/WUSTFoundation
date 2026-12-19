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
            "/zhsuser/login/code", "/login", "/zhsuser/login/isLogin"])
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
            "/zhsuser/login/code", "/login", "/zhsuser/login/isLogin"])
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
        #expect(fixture.requests().count == 3)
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
        #expect(fixture.requests().count == 1)
    }

    @Test(arguments: [-5, -7, -13])
    func additionalAccountStepsRemainExplicit(_ status: Int) async throws {
        let fixture = try Fixture(status: status)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 1)
    }

    @Test func HTTP200AndSuccessfulPasswordResponseDoNotProveLogin() async throws {
        let fixture = try Fixture(signedIn: false)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        #expect(fixture.requests().count == 3)
    }

    @Test func automaticSchoolChangeUsesFreshVerificationAndPersistsAfterSSO() async throws {
        let fixture = try Fixture(rejections: 1)
        defer { fixture.close() }
        try await fixture.automatic()
        #expect(fixture.requests().map { $0.url!.path } == [
            "/zhsuser/login/code", "/zhsuser/certify/getAllSchool", "/zhsuser/login/code",
            "/zhsuser/login/selectSchool/test", "/login", "/zhsuser/login/isLogin"])
        #expect(fixture.confirmed == 901)
        let next = try ZhihuishuClient(studentID: "synthetic-student", sessionConfiguration: fixture.config, defaultsSuite: fixture.id)
        try await next.login(password: "test", verification: .init(validation: "fresh"), hasAcceptedTerms: true)
        #expect(fixture.selections == ["schoolId=901", "schoolId=901"])
        #expect(fixture.requests().filter { $0.url?.lastPathComponent == "getAllSchool" }.count == 1)
    }

    @Test func manualSchoolChangeRequiresAnotherChallenge() async throws {
        let fixture = try Fixture(rejections: 1)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.schoolChanged) {
            try await fixture.client.login(password: "test", verification: .init(validation: "first"), hasAcceptedTerms: true)
        }
        #expect(fixture.confirmed == 0)
        try await fixture.client.login(password: "test", verification: .init(validation: "next"), hasAcceptedTerms: true)
        #expect(fixture.selections == ["schoolId=901"])
        #expect(fixture.confirmed == 901)
    }

    @Test func defaultSchoolAndNoUnconfirmedWrites() async throws {
        let fixture = try Fixture(rejections: 0, signedIn: false)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) { try await fixture.automatic() }
        #expect(fixture.selections == ["schoolId=843"])
        #expect(fixture.confirmed == 0)
        let changed = try Fixture(rejections: 1, signedIn: false)
        defer { changed.close() }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) { try await changed.automatic() }
        #expect(changed.confirmed == 0)
    }

    @Test(arguments: [0, 843, 901])
    func noMissingUnchangedOrRepeatedSchoolRetry(_ id: Int) async throws {
        let fixture = try Fixture(rejections: 2, schoolID: id)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.schoolUnavailable) { try await fixture.automatic() }
        #expect(fixture.requests().count == (id == 901 ? 3 : 2))
        #expect(fixture.confirmed == 0)
    }

    @Test func genericFailureDoesNotLookUpSchools() async throws {
        let fixture = try Fixture(status: -99)
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.rejected(-99)) { try await fixture.automatic() }
        #expect(fixture.requests().count == 1)
    }

    @Test func cannotReuseVerificationWhenSchoolChanges() async throws {
        let fixture = try Fixture(rejections: 1)
        defer { fixture.close() }
        let token = ZhihuishuCaptchaResult(validation: "single-use")
        await #expect(throws: ZhihuishuLoginError.verificationExpired) {
            try await fixture.client.loginAutomatically(password: "test", hasAcceptedTerms: true, verificationProvider: { token })
        }
        #expect(fixture.requests().count == 2)
        #expect(fixture.confirmed == 0)
    }

    @Test func cancellationPreventsCredentialSubmission() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let task = Task {
            try await fixture.client.login(password: "synthetic-password", verification: .init(validation: "synthetic"), hasAcceptedTerms: true)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.requests().isEmpty)
    }
}

private struct Fixture {
    let id = UUID().uuidString
    let client: ZhihuishuClient
    let config = URLSessionConfiguration.ephemeral
    var confirmed: Int { UserDefaults(suiteName: id)!.integer(forKey: ZhihuishuClient.schoolKey) }
    var selections: [String] { requests().compactMap { $0.url?.path.hasSuffix("/selectSchool/test") == true ? $0.url?.query : nil } }
    func automatic() async throws {
        try await client.loginAutomatically(password: "test", hasAcceptedTerms: true, verificationProvider: {
            .init(validation: UUID().uuidString)
        })
    }
    init(status: Int = 1, rejections: Int? = nil, signedIn: Bool = true, schoolID: Int = 901) throws {
        config.protocolClasses = [ZhihuishuProtocol.self]
        config.httpAdditionalHeaders = ["X-Zhihuishu-Test": id]
        ZhihuishuProtocol.register(id, status: status, signedIn: signedIn, rejections: rejections, schoolID: schoolID)
        client = try ZhihuishuClient(studentID: "synthetic-student", sessionConfiguration: config, defaultsSuite: id)
    }
    func requests() -> [URLRequest] { ZhihuishuProtocol.requests(id) }
    func close() {
        ZhihuishuProtocol.remove(id)
        UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
    }
}

private final class ZhihuishuProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        let status: Int; let signedIn: Bool; let rejections: Int?; let schoolID: Int
        var requests: [URLRequest] = []
    }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var states: [String: State] = [:]
    static func register(_ id: String, status: Int, signedIn: Bool, rejections: Int?, schoolID: Int) {
        lock.lock(); defer { lock.unlock() }
        states[id] = State(status: status, signedIn: signedIn, rejections: rejections, schoolID: schoolID)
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
        case "/zhsuser/certify/getAllSchool":
            object = ["listSchool": state.schoolID == 0 ? [] : [["schoolId":state.schoolID,"name":"武汉科技大学"]]]
        case "/zhsuser/login/code":
            if let limit = state.rejections, state.requests.filter({ $0.url?.path == url.path }).count <= limit {
                object = ["status":-99, "msg":"学校ID无效"]
            } else if state.status == 1 {
                var data = ["pwd":"synthetic-once-password"]
                if state.rejections != nil { data["uuid"] = "test" }
                object = ["status":1,"rt":data]
            } else {
                object = ["status":state.status,"msg":"登录失败","rt":"synthetic-error-detail"]
            }
        case "/login", "/zhsuser/login/selectSchool/test": object = [:]
        case "/zhsuser/login/isLogin": object = ["rt":state.signedIn]
        default: return nil
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return (response, data)
    }
}
