import Foundation
import Testing
@testable import WUSTFoundation

struct AuthServerLoginTests {
    private let loginURL = URL(string: "https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F")!
    private let form = """
    <form id="pwdFromId" action="/authserver/login" method="post">
      <input id="pwdEncryptSalt" type="hidden" value="0123456789abcdef">
      <input name="execution" type="hidden" value="test-execution">
      <input name="_eventId" type="hidden" value="submit">
      <input name="cllt" type="hidden" value="userNameLogin">
      <input name="passwordText" type="password">
    </form>
    """

    @Test func formKeepsExecutionAndServiceAndEncryptsPassword() throws {
        let request = try AuthServerLoginService.submission(html: form, loginURL: loginURL,
                                                            username: "test+account", password: "synthetic-password")
        #expect(request.url == loginURL)
        #expect(request.httpMethod == "POST")
        let bodyData = try #require(request.httpBody)
        let body = try #require(String(data: bodyData, encoding: .utf8))
        let values = URLComponents(string: "https://test.invalid/?" + body)?.queryItems ?? []
        let fields = Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value ?? "") })
        #expect(fields["username"] == "test+account")
        #expect(fields["execution"] == "test-execution")
        #expect(fields["_eventId"] == "submit")
        #expect(fields["passwordText"] == nil)
        #expect(!body.contains("synthetic-password"))
        let encrypted = try #require(fields["password"])
        #expect(Data(base64Encoded: encrypted) != nil)
    }

    @Test func missingExecutionIsRejectedBeforeCredentialsAreSubmitted() {
        let invalid = form.replacingOccurrences(of: "name=\"execution\"", with: "name=\"other\"")
        #expect(throws: AuthServerLoginError.invalidForm) {
            try AuthServerLoginService.submission(html: invalid, loginURL: loginURL, username: "test", password: "test")
        }
    }

    @Test func foreignFormActionIsRejected() {
        let invalid = form.replacingOccurrences(of: "action=\"/authserver/login\"", with: "action=\"https://other.invalid/authserver/login\"")
        #expect(throws: AuthServerLoginError.invalidForm) {
            try AuthServerLoginService.submission(html: invalid, loginURL: loginURL, username: "test", password: "test")
        }
    }

    @Test func bootstrapHTTPFailureIsNotAuthenticationSuccess() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthServerFailureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        await #expect {
            try await AuthServerLoginService().login(username: "test", password: "test", using: session)
        } throws: { ($0 as? WUSTFailure)?.reason == .http(503) }
    }

    @Test func loginMaintenanceDoesNotDependOnDiagnosticScope() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthServerFailureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "https://auth.wust.edu.cn/test-maintenance"))
        await #expect(throws: WUSTFailureReason.maintenance) {
            try await AuthServerLoginService.load(URLRequest(url: url), using: session)
        }
    }

    @Test func redirectsStayWithinTheSelectedServiceAndNeverReplayCredentials() throws {
        let service = SchoolLoginDestination.teaching.serviceURL
        let policy = AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: service)
        let login = try #require(URL(string: "https://auth.wust.edu.cn/authserver/login"))
        let home = service.appendingPathComponent("home")
        #expect(policy.permits(URLRequest(url: service), from: login))
        #expect(policy.permits(URLRequest(url: home), from: service))
        #expect(policy.permits(URLRequest(url: login), from: service))
        #expect(!policy.permits(URLRequest(url: home), from: login))
        for address in ["https://other.invalid/receive", "https://auth.wust.edu.cn:8443/",
                        "http://bkjx.wust.edu.cn/jsxsd/", "https://bkjx.wust.edu.cn:8443/jsxsd/",
                        "https://user@bkjx.wust.edu.cn/jsxsd/", "https://fysso.chaoxing.com/cassso/whkjdx"] {
            let request = URLRequest(url: try #require(URL(string: address)))
            #expect(!policy.permits(request, from: login))
            #expect(!policy.permits(request, from: service))
        }
        var post = URLRequest(url: service)
        post.httpMethod = "POST"
        #expect(!policy.permits(post, from: login))
        post.httpMethod = "GET"
        post.httpBody = Data("fixture".utf8)
        #expect(!policy.permits(post, from: login))
    }
}

private final class AuthServerFailureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "auth.wust.edu.cn" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let maintenance = request.url?.path == "/test-maintenance"
        let response = HTTPURLResponse(url: request.url!, statusCode: maintenance ? 200 : 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: maintenance ? Data(CompatibilitySamples.delayedMaintenance.utf8) : Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func casLeadingByteOrderMarkPreservesLoginAndErrorClassification() throws {
    let login = Data("\u{feff}\r\n <!DOCTYPE html><html><body><form id='pwdFromId'></form></body></html>".utf8)
    try ParsingDiagnostics.validate(login, expecting: .html)
    let doubleMark = Data("\u{feff}".utf8) + login
    try ParsingDiagnostics.validate(doubleMark, expecting: .html)
    #expect(try AuthServerLoginService.decodePage(doubleMark).hasPrefix("\r\n <!DOCTYPE"))
    #expect(throws: WUSTFailureReason.loginPage) {
        try ParsingDiagnostics.validate(doubleMark, expecting: .json)
    }
    #expect(throws: WUSTFailureReason.loginPage) { try ParsingDiagnostics.validate(login, expecting: .json) }
    #expect(throws: WUSTFailureReason.maintenance) {
        try ParsingDiagnostics.validate(Data("\u{feff}<html>系统维护</html>".utf8), expecting: .html)
    }
    #expect(throws: WUSTFailureReason.empty) {
        try ParsingDiagnostics.validate(Data("\u{feff} \n".utf8), expecting: .html)
    }
    try ParsingDiagnostics.validate(Data("\u{feff} {\"ok\":true}".utf8), expecting: .json)
    #expect(throws: WUSTFailureReason.unexpectedContent) {
        try ParsingDiagnostics.validate(Data("not html".utf8), expecting: .html)
    }
}
