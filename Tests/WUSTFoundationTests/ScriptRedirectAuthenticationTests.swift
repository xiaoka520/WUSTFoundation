import Foundation
import Testing
@testable import WUSTFoundation

/// An expired teaching session can be answered with HTTP 200 and a page whose script navigates
/// back to the auth server. Every undergraduate page entry point must classify that as an
/// authentication failure so clients can renew the session silently instead of surfacing a
/// parse error.
@Suite(.serialized)
struct ScriptRedirectAuthenticationTests {
    private static let teachingPage = URL(string: "https://bkjx.wust.edu.cn/jsxsd/xskb/xskb_list.do")!
    private static let loginRedirect = ExpiredTimetableProtocol.body

    private static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExpiredTimetableProtocol.self]
        return configuration
    }

    private static func client() throws -> WUSTLoginClient {
        try WUSTLoginClient(username: "test-account", sessionConfiguration: configuration)
    }

    @Test(arguments: [
        "<script>window.location.href='https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F';</script>",
        "<script>var url='https://auth.wust.edu.cn/authserver/login'; location.replace(url);</script>",
        "<script>location.href='https://atrust.wust.edu.cn/controller/v1/public/verify?ticket=synthetic';</script>"
    ])
    func teachingPageScriptNavigationToAuthIsAnAuthenticationFailure(_ body: String) {
        let data = Data(body.utf8)
        #expect(AuthServerNavigation.teachingAuthenticationTarget(data: data, url: Self.teachingPage) != nil)
    }

    @Test(arguments: [
        "<html><body><form id='Form1'></form></body></html>",
        "<script>window.location.href='/jsxsd/framework/xsMain.jsp';</script>",
        "<script>var url='https://bkjx.wust.edu.cn/jsxsd/xskb/xskb_list.do'; location.href=url;</script>",
        "// window.location.href='https://auth.wust.edu.cn/authserver/login';",
        "<script>location.href=buildNextUrl();</script>",
        "<script>window.location.href='https://auth.wust.edu.cn.evil.invalid/lyuapServer/login'</script>",
        "<script>window.location.href='http://auth.wust.edu.cn/lyuapServer/login'</script>",
        "<script>window.location.href='https://auth.wust.edu.cn/lyuapServer/loginHelp'</script>",
        "<script>/* window.location.href='https://auth.wust.edu.cn/lyuapServer/login' */</script>",
        "<script>window.location.href='https://auth.wust.edu.cn.evil.invalid/authserver/login';</script>"
    ])
    func legitimateTeachingPagesAreNotAuthenticationFailures(_ body: String) {
        let data = Data(body.utf8)
        #expect(AuthServerNavigation.teachingAuthenticationTarget(data: data, url: Self.teachingPage) == nil)
    }

    @Test func verificationTakesPriorityOverLoginNavigation() throws {
        let html = "<script>location.href='https://auth.wust.edu.cn/authserver/login';</script>"
            + "<script>location.href='https://auth.wust.edu.cn/authserver/reAuthCheck/reAuthLoginView.do';</script>"
        let target = try #require(AuthServerNavigation.teachingAuthenticationTarget(data: Data(html.utf8), url: Self.teachingPage))
        #expect(target.requiresUserVerification)
        #expect(!target.requiresLogin)
    }

    @Test func onlyTeachingHostPagesAreInspected() {
        let data = Data(Self.loginRedirect.utf8)
        let authPage = URL(string: "https://auth.wust.edu.cn/authserver/login")!
        #expect(AuthServerNavigation.teachingAuthenticationTarget(data: data, url: authPage) == nil)
        #expect(AuthServerNavigation.teachingAuthenticationTarget(data: data, url: nil) == nil)
    }

    @Test func timetablePageWithScriptLoginRedirectRequiresAuthentication() async throws {
        let session = URLSession(configuration: Self.configuration)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: Self.teachingPage)
        await #expect(throws: TimetableError.authenticationRequired) {
            _ = try await TimetablePageLoader().fetch(request, using: session)
        }
    }

    @Test func clientNormalizesScriptLoginRedirectToNotAuthenticated() async throws {
        let client = try Self.client()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let term = AcademicTerm(id: "2026-2027-1", name: "示例学期")
        await #expect {
            _ = try await client.fetchTimetable(term: term)
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        // The client must now regard the session as invalid rather than retrying the same cookie forever.
        let result = try await client.ensureSession()
        #expect(!isAuthenticated(result))
    }
}

/// A self-contained server so this suite never races with `WUSTLoginClientTests` over the shared
/// `LoginTestServer`. The timetable entry page answers with the script-redirect body that a real
/// expired session produces; session validation and student info succeed normally.
private final class ExpiredTimetableProtocol: URLProtocol, @unchecked Sendable {
    static let body = "<html><head><script>window.location.href='https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F';</script></head><body></body></html>"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url?.path ?? ""
        let text: String
        switch path {
        case "/jsxsd/framework/blankPage.jsp": text = ""
        case "/jsxsd/grxx/xsxx":
            var rows = Array(repeating: Array(repeating: "synthetic", count: 5), count: 50)
            rows[2] = ["院系：示例院系", "专业：示例专业", "", "班级：示例班级", "学号：test-account"]
            CompatibilitySamples.labelStudentCard(&rows)
            text = "<table id='xjkpTable'><tbody>" + rows.map { "<tr>" + $0.map { "<td>" + $0 + "</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>"
        case "/jsxsd/xskb/xskb_list.do": text = Self.body
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func unreadableNavigationIsDiagnosedWithoutRenewingCAS() {
    let events = TestLocked<[WUSTDiagnosticEvent]>([])
    let trace = ParsingDiagnostics.Trace(operation: .login, id: UUID(), retry: 0) { event in
        events.withLock { $0.append(event) }
    }
    let target = ParsingDiagnostics.$trace.withValue(trace) {
        AuthServerNavigation.teachingAuthenticationTarget(data: Data([0xff, 0xfe, 0xff]), url: URL(string: "https://bkjx.wust.edu.cn/"))
    }
    #expect(target == nil)
    let failures = events.withLock { $0.compactMap(\.failure) }
    #expect(failures.count == 1 && failures.first?.code == .format)
    #expect(failures.first?.requiresReauthentication == false)
}
