import Foundation
import Testing
@testable import WUSTFoundation

struct CampusNoticeLoginTests {
    @Test func onlyExplicitCampusNoticeAuthenticationRenews() {
        let site = SchoolLoginDestination.campusNotices
        #expect(site.requiresRenewal(NoticeError.authenticationRequired))
        #expect(!site.requiresRenewal(NoticeError.unexpectedStatusCode(403)))
        #expect(!site.requiresRenewal(NoticeError.bodyNotFound))
        #expect(!site.requiresRenewal(PersonalCenterError.authenticationRequired))
        #expect(!SchoolLoginDestination.personalCenter.requiresRenewal(NoticeError.authenticationRequired))
        #expect(site.signInRequired as? NoticeError == .authenticationRequired)
    }

    @Test func campusCallbackRejectsOtherOriginsAndWrites() throws {
        let source = NoticeURL.campusCallback
        let response = try #require(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        let callback = "http://www.wust.edu.cn/system/resource/code/auth/caslogin.jsp"
        let target = callback + ";jsessionid=example123"
        var request = URLRequest(url: try #require(URL(string: target)))
        let upgraded = NoticeURL.secureCallbackRequest(request, from: response)
        #expect(upgraded?.url?.absoluteString == source.absoluteString)
        request.httpMethod = "POST"
        #expect(NoticeURL.secureCallbackRequest(request, from: response) == nil)
        for other in [callback + "/unrelated", target + "/other", callback.replacingOccurrences(of: "www.", with: "other."),
                      callback.replacingOccurrences(of: ".cn/", with: ".cn:8080/")] {
            let invalid = URLRequest(url: try #require(URL(string: other)))
            #expect(NoticeURL.secureCallbackRequest(invalid, from: response) == nil)
        }
    }

    @Test func noticeTicketOnlyFollowsTheHTTPSCallback() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let source = try #require(URL(string: "https://auth.wust.edu.cn/authserver/login"))
        let response = try #require(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        let request = URLRequest(url: try #require(URL(string: NoticeURL.campusServiceID + "?ticket=synthetic")))
        let policy = AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: NoticeURL.campusCallback)
        policy.urlSession(session, task: session.dataTask(with: source), willPerformHTTPRedirection: response, newRequest: request) {
            #expect($0?.url?.absoluteString == NoticeURL.campusCallback.absoluteString + "?ticket=synthetic")
        }
        let other = try #require(HTTPURLResponse(url: NoticeSource.campus.listURL, statusCode: 302, httpVersion: nil, headerFields: nil))
        #expect(NoticeURL.secureCallbackRequest(request, from: other) == nil)
    }

    @Test func noticeVerificationKeepsTheRegisteredServiceIdentifier() throws {
        let view = try #require(URL(string: "https://auth.wust.edu.cn/authserver/reAuthCheck/reAuthLoginView.do"))
        func challenge(_ service: String) throws -> AuthServerReAuthChallenge {
            let html = #"<script>var reAuthParams = {"reAuthUserId":"fixture","service":"\#(service)","reAuthType":"3"};</script>"#
            return try AuthServerReAuthService.challenge(from: Data(html.utf8), url: view)
        }
        let value = try challenge(NoticeURL.campusServiceID)
        #expect(value.service == NoticeURL.campusCallback)
        #expect(AuthServerReAuthService.submitFields(for: value)["service"] == NoticeURL.campusServiceID)
        #expect { try challenge("http://other.invalid/") } throws: { ($0 as? WUSTFailure)?.code == .format }
    }

    @Test func onlyCampusSiteCookiesTransfer() throws {
        let source = try #require(URLSessionConfiguration.ephemeral.httpCookieStorage)
        let target = try #require(URLSessionConfiguration.ephemeral.httpCookieStorage)
        for host in ["www.wust.edu.cn", "auth.wust.edu.cn", "jwc.wust.edu.cn", ".wust.edu.cn"] {
            source.setCookie(try #require(HTTPCookie(properties: [.name: "fixture", .value: "synthetic", .path: "/", .domain: host])))
        }
        NoticeService.copyCampusCookies(from: source, to: target)
        #expect(target.cookies?.map(\.domain) == ["www.wust.edu.cn"])
    }
}
