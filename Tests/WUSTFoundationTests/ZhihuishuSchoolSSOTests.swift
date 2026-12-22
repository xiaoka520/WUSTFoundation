import Foundation
import Testing
@testable import WUSTFoundation

struct ZhihuishuSchoolSSOTests {
    @Test func restoreRejectsWrongProfileAndNeverFallsBackToLogin() async throws {
        let snapshot = ZhihuishuSessionSnapshot(studentID: "student", cookies: [])
        await #expect(throws: ZhihuishuLoginError.invalidInput) {
            try await WUSTLoginClient.restoreZhihuishuSession(snapshot, studentID: "other")
        }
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

    @Test(arguments: ["valid", "foreign", "repeat"])
    func serviceSpecificFormChecksCallback(_ mode: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SchoolSSOFixture.self]
        config.httpAdditionalHeaders = ["X-Test-School": "yes", "X-Test-Form": mode]
        let school = URLSession(configuration: config)
        defer { school.invalidateAndCancel() }
        config.httpAdditionalHeaders = [:]
        let client = try ZhihuishuSchoolSession(studentID: "student", sessionConfiguration: config)
        try await confirmation("Only one CAS submission") { submitted in
            do {
                try await client.signInThroughSchool(school) { url, html in
                    submitted()
                    #expect(url.host == "auth.wust.edu.cn")
                    #expect(html.contains("pwdFromId"))
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    return request
                }
                #expect(mode == "valid")
                #expect(try await client.isLoggedIn())
            } catch ZhihuishuLoginError.additionalVerificationRequired {
                #expect(mode != "valid")
            }
        }
    }

    @Test func signedOutSchoolDoesNotStartSSO() async throws {
        let client = try WUSTLoginClient(username: "student")
        do {
            _ = try await client.prepareZhihuishuSession()
            Issue.record("Expected an authenticated school session")
        } catch WUSTLoginClientError.notAuthenticated {}
    }

    @Test func lockedOrMalformedTransitCannotExchangeCredential() throws {
        let key = UUID().uuidString
        let transit = "https://login.zhihuishu.com/wxTransit/3?cacheId=" + key
        #expect(try ZhihuishuSchoolSSO.transitKey(URL(string: transit)!) == key)
        for url in [transit + "&isLock=1", transit + "&cacheId=duplicate",
                    transit.replacingOccurrences(of: "https:", with: "http:"),
                    transit.replacingOccurrences(of: ".com/", with: ".com.example/"),
                    transit.replacingOccurrences(of: key, with: "bad%2Fkey")] {
            #expect(throws: ZhihuishuLoginError.self) {
                try ZhihuishuSchoolSSO.transitKey(URL(string: url)!)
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
            if let mode = request.value(forHTTPHeaderField: "X-Test-Form"),
               request.httpMethod == "GET" || mode == "repeat" {
                body = #"<form id="pwdFromId"></form>"#
            } else if request.value(forHTTPHeaderField: "X-Test-Form") == "foreign" {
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
