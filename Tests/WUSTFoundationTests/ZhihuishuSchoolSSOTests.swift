import Foundation
import Testing
@testable import WUSTFoundation
struct ZhihuishuSchoolSSOTests {
    @Test func restoreRejectsWrongProfileAndNeverFallsBackToLogin() async throws {
        let snapshot = ZhihuishuSessionSnapshot(studentID: "student", cookies: [])
        await #expect {
            try await WUSTLoginClient.restoreZhihuishuSession(snapshot, studentID: "other")
        } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        let expired = try await WUSTLoginClient.restoreZhihuishuSession(snapshot, studentID: "student")
        #expect(expired == nil)
    }
    @Test func schoolLoginConfirmsStatusInSeparateSession() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SchoolSSOFixture.self]
        config.httpAdditionalHeaders = ["X-Test-School": "yes"]
        let school = URLSession(configuration: config)
        config.httpAdditionalHeaders = [:]
        defer { school.invalidateAndCancel() }
        let client = try ZhihuishuSchoolSession(studentID: "student", sessionConfiguration: config)
        try await client.signInThroughSchool(school)
        #expect(try await client.isLoggedIn())
    }
    @Test(arguments: ["form", "foreign"])
    func serviceRejectionNeverSubmitsCredentials(_ mode: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SchoolSSOFixture.self]
        config.httpAdditionalHeaders = ["X-Test-School": "yes", "X-Test-Form": mode]
        let school = URLSession(configuration: config)
        defer { school.invalidateAndCancel() }
        config.httpAdditionalHeaders = [:]
        let client = try ZhihuishuSchoolSession(studentID: "student", sessionConfiguration: config)
        if mode == "form" {
            await #expect(throws: WUSTLoginClientError.notAuthenticated) {
                try await client.signInThroughSchool(school, loginUserAgent: "SchoolAgent")
            }
        } else {
            await #expect {
                try await client.signInThroughSchool(school, loginUserAgent: "SchoolAgent")
            } throws: { ($0 as? WUSTFailure)?.code == .redirect }
        }
    }
    @Test func signedOutSchoolDoesNotStartSSO() async throws {
        let client = try WUSTLoginClient(username: "student")
        do {
            _ = try await client.prepareZhihuishuSession()
            Issue.record("Expected an authenticated school session")
        } catch let failure as WUSTFailure { #expect(failure.code == .expired) }
    }
    @Test func lockedOrMalformedTransitCannotExchangeCredential() throws {
        let key = UUID().uuidString
        let transit = "https://login.zhihuishu.com/wxTransit/3?cacheId=" + key
        #expect(try ZhihuishuSchoolSSO.transitKey(URL(string: transit)!) == key)
        #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try ZhihuishuSchoolSSO.transitKey(URL(string: transit + "&isLock=1")!)
        }
        let malformed: [(String, WUSTErrorCode)] = [
            (transit + "&cacheId=duplicate", .inconsistent),
            (transit.replacingOccurrences(of: "https:", with: "http:"), .redirect),
            (transit.replacingOccurrences(of: ".com/", with: ".com.example/"), .redirect),
            (transit.replacingOccurrences(of: key, with: "bad%2Fkey"), .format),
            (String(transit.prefix(while: { $0 != "?" })), .missing)
        ]
        for (url, code) in malformed {
            #expect { try ZhihuishuSchoolSSO.transitKey(URL(string: url)!) } throws: {
                ($0 as? WUSTFailure)?.code == code && !String(reflecting: $0).contains(key)
            }
        }
    }
    @Test func requiresMatchingSchoolAndStudent() throws {
        for (school, code) in [(843, "another"), (123, "student")] {
            let json = """
            {"status":200,"rt":{"mobile":"masked","certifyList":[{"schoolId":\(school),"code":"\(code)"}]}}
            """
            let profile = try JSONDecoder().decode(ZhihuishuSchoolSSO.Profile.self, from: Data(json.utf8))
            #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
                try profile.check("student")
            }
        }
    }
}
private final class SchoolSSOFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let key = "00000000-0000-0000-0000-000000000001"
        let url = request.url!
        let schoolRequest = request.value(forHTTPHeaderField: "X-Test-School") == "yes"
        #expect(schoolRequest == (url.host == "auth.wust.edu.cn"))
        var location: String?
        var body = ""
        switch url.path {
        case "/api/authorize":
            location = "https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fzhsoc.zhihuishu.com%2Fapi%2Fcallback%3Fsource%3Dwust%26platformType%3D1"
        case "/authserver/login":
            #expect(request.httpMethod == "GET")
            let mode = request.value(forHTTPHeaderField: "X-Test-Form")
            if mode != nil { #expect(request.value(forHTTPHeaderField: "User-Agent") == "SchoolAgent") }
            if mode == "form" {
                body = #"<form id="pwdFromId"></form>"#
            } else if mode == "foreign" {
                location = "https://example.invalid/api/callback?ticket=synthetic"
            } else {
                if request.httpMethod == "GET" {
                    #expect(request.value(forHTTPHeaderField: "User-Agent") == AuthServerRequestHeaders.userAgent)
                }
                location = ZhihuishuSchoolSSO.service + "&ticket=synthetic"
            }
        case "/api/callback":
            location = "https://user.zhihuishu.com/zhsuser/oauth/school/ssologin/callback?code=synthetic"
        case "/zhsuser/oauth/school/ssologin/callback":
            location = "https://login.zhihuishu.com/wxTransit/3?cacheId=" + key + "&isLock=0"
        case "/zhsuser/user/cache/" + key:
            body = #"{"status":200,"rt":{"mobile":"masked","certifyList":[{"schoolId":843,"code":"student"}]}}"#
        case "/zhsuser/login/code/skipSet/" + key:
            #expect(request.httpMethod == "POST")
            #expect(request.httpBody == nil)
            body = #"{"status":1,"rt":{"pwd":"synthetic"}}"#
        case "/login":
            #expect(url.host == "passport.zhihuishu.com")
        case "/zhsuser/login/isLogin":
            body = #"{"rt":true}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: location == nil ? 200 : 302,
                                       httpVersion: nil, headerFields: location.map { ["Location": $0] })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
