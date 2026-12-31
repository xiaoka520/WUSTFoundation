import Foundation
import Testing
@testable import WUSTFoundation
struct WeLearnClientTests {
    @Test(arguments: ["", "example@example.invalid"])
    func restoreRoundTrip(account: String) async throws {
        let cookie = try #require(HTTPCookie(properties: [
            .name: ".AspNet.Cookies", .value: "sample", .domain: "welearn.sflep.com", .path: "/"
        ]))
        let saved = try #require(WeLearnSessionSnapshot.Cookie(cookie))
        let snapshot = WeLearnSessionSnapshot(account: account, cookies: [saved])
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WeLearnSessionSnapshot.self, from: encoded)
        let restored = try await WeLearnClient.restoreSession(decoded, protocols: [WeLearnFixture.self])
        let client = try #require(restored)
        #expect(client.account == account)
        let exported = try await client.sessionSnapshot()
        #expect(exported.cookies.first?.value == "sample")
        try await client.clearSession()
        await #expect { _ = try await client.sessionSnapshot() } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
    }
    @Test func restoreRejectsInvalidCookiesAndDistinguishesFailures() async throws {
        func snapshot(_ domain: String, expires: Date? = nil) throws -> WeLearnSessionSnapshot {
            var props: [HTTPCookiePropertyKey: Any] = [.name: "fixture", .value: "1", .domain: domain, .path: "/"]
            if let expires { props[.expires] = expires }
            let cookie = try #require(HTTPCookie(properties: props))
            return .init(account: "", cookies: [cookie].compactMap(WeLearnSessionSnapshot.Cookie.init))
        }
        #expect(try snapshot("welearn.sflep.com.example.org").cookies.isEmpty)
        let expired = try snapshot("welearn.sflep.com", expires: .distantPast)
        #expect(try await WeLearnClient.restoreSession(expired, protocols: [WeLearnFixture.self]) == nil)
        let valid = try snapshot("welearn.sflep.com")
        #expect(try await WeLearnClient.restoreSession(valid, protocols: [ExpiredFixture.self]) == nil)
        await #expect(throws: URLError.self) {
            _ = try await WeLearnClient.restoreSession(valid, protocols: [OfflineFixture.self])
        }
    }
    @Test func appleCallbackIsBoundToOneSession() async throws {
        let client = WeLearnClient(appleProtocols: [WeLearnFixture.self])
        let start = try await client.beginApple()
        #expect(start.host == "sso.sflep.com" && start.path == "/idsvr/external/challenge")
        #expect(start.query?.contains("scheme=Apple") == true)
        let callback = URL(string: "https://welearn.sflep.com/signin-sflep?code=test&state=fixture")!
        await #expect {
            try await client.completeApple(URL(string: callback.absoluteString + "changed")!)
        } throws: { ($0 as? WUSTFailure)?.code == .redirect }
        _ = try await client.beginApple()
        let cookies = ["sso.sflep.com", ".sflep.com", "appleid.apple.com", "sso.sflep.com.example.org"].compactMap {
            HTTPCookie(properties: [.name: "fixture", .value: "sample", .domain: $0, .path: "/"])
        }
        try await client.completeApple(callback, ssoCookies: cookies)
        let snapshot = try await client.sessionSnapshot()
        #expect(Set(snapshot.cookies.map(\.domain)) == ["sso.sflep.com", ".sflep.com"])
        await #expect(throws: WeLearnLoginError.invalidStep) { try await client.completeApple(callback) }
    }
    @Test func renewOnRestoreAndDuringTaskFetch() async throws {
        let cookie = try #require(HTTPCookie(properties: [
            .name: "fixture", .value: "sample", .domain: "sso.sflep.com", .path: "/idsvr"
        ]))
        let saved = try #require(WeLearnSessionSnapshot.Cookie(cookie))
        let snapshot = WeLearnSessionSnapshot(account: "", cookies: [saved])
        let restored = try await WeLearnClient.restoreSession(snapshot, protocols: [RenewalFixture.self])
        let client = try #require(restored)
        #expect(try await client.pendingTasks().isEmpty)
        #expect(try await client.sessionSnapshot().cookies.contains(saved))
        #expect(try await WeLearnClient.restoreSession(snapshot, protocols: [RenewalFixture.self]) == nil)
    }
    @Test func onlyUnfinishedTasks() async throws {
        let client = WeLearnClient(appleProtocols: [WeLearnFixture.self])
        let tasks = try await client.fetchCourseTasks()
        #expect(tasks.map(\.id) == ["11:123", "13:123"])
        #expect(tasks.first?.deadline == ISO8601DateFormatter().date(from: "2026-12-24T02:56:00Z"))
    }
    @Test func encodingAndRedirectScope() {
        let result = WeLearnClient.encode("päss+字", milliseconds: 1_700_000_000_001)
        #expect(result.timestamp == 1_700_000_000_006)
        #expect(result.password == "MTcwMDAwMDAwMDAwNio3MGMzYTQ3MzczMmJlNWFkOTc=")
        #expect(WeLearnClient.form(["account": "a+b@a.cn"]) == "account=a%2Bb%40a.cn")
        for url in ["http://sso.sflep.com", "https://welearn.sflep.com.example.org", "https://sso.sflep.com:444"] {
            #expect(!WeLearnClient.allowed(URL(string: url)!))
        }
    }
    @Test func rejectsMismatchedCallback() async throws {
        let client = try WeLearnClient(account: "other@example.invalid", protocols: [WeLearnFixture.self])
        await #expect {
            try await client.login(password: "sample")
        } throws: { ($0 as? WUSTFailure)?.code == .redirect }
    }
    @Test func verificationSteps() async throws {
        let client = try WeLearnClient(account: "example@example.invalid", protocols: [WeLearnFixture.self])
        await #expect { try await client.sendSMS() } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
        #expect(try await client.login(password: "sample") == .imageRequired)
        #expect(try await client.loadCaptcha() == Data([1, 2, 3]))
        #expect(try await client.login(password: "sample", imageCode: "Ab12") == .smsRequired)
        try await client.sendSMS()
        #expect(try await client.verifySMS(code: "123456") == .authenticated)
        try await client.clearSession()
        await #expect { try await client.verifySMS(code: "123456") } throws: { ($0 as? WUSTFailure)?.code == .staleStep }
    }
}
private final class WeLearnFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let target = "/connect/authorize/callback?client_id=welearn_web&redirect_uri=https%3A%2F%2Fwelearn.sflep.com%2Fsignin-sflep&state=fixture"
        var url = request.url!
        let response: String
        switch url.path {
        case "/ajax/authCourse.aspx":
            #expect(request.value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
            response = #"{"ret":0,"clist":[{"cid":11,"name":"English","taskcount":1},{"cid":12,"taskcount":0},{"cid":13,"name":"Writing","taskcount":1}]}"#
        case "/student/course_info.aspx":
            let query = url.query ?? ""
            #expect(["cid=11", "cid=13"].contains(query))
            response = "action=gettasklist&\(query)&classid=22&uid=33&s="
        case "/ajax/task.aspx":
            #expect(url.query?.contains("classid=22&uid=33&s=20&pi=0") == true)
            response = #"""
            {"ret":0,"count":3,"list":[
              {"Status":"未完成","TaskName":"unit 2","TaskTypeName":"课程提醒",
               "TaskHref":"StartTaskScoReminder(123);","EndDateStr":"2026/12/24 10:56"},
              {"Status":"88 分","EndDateStr":"2099/12/17 18:08"},
              {"Status":"已完成"}]}
            """#
        case "/user/prelogin.aspx":
            url = URL(string: "https://sso.sflep.com/idsvr/transfer.html?" + WeLearnClient.form(["returnUrl": target]))!
            response = ""
        case "/idsvr/account/login":
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = stream.read(&buffer, maxLength: 4096)
                if count > 0 { data = Data(buffer.prefix(count)) }
            }
            let body = String(decoding: data, as: UTF8.self)
            #expect(body.contains("pwd=") && !body.contains("sample"))
            if body.contains("account=other%40") {
                response = #"{"code":0,"data":"\#(target)changed"}"#
                break
            }
            response = body.contains("sign=a%2Bb") ? #"{"code":0,"extraCheck":{"vcToken":"test"}}"# : #"{"code":100}"#
        case "/captcha":
            response = #"{"image":"data:image/jpeg;base64,AQID","sign":"a+b"}"#
        case "/idsvr/account/LoginVerifyCode/Produce":
            response = #"{"code":0,"data":true}"#
        case "/idsvr/account/LoginVerifyCode/Consume":
            response = #"{"code":0,"data":"\#(target)"}"#
        case "/idsvr/connect/authorize/callback", "/signin-sflep":
            response = ""
        case "/User/loginconfirm.aspx":
            response = "<script>parent.login_success(0)</script>"
        default:
            Issue.record("Unexpected path: \(url.path)")
            response = ""
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
private final class ExpiredFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": "/user/prelogin.aspx"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
private final class OfflineFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}
private final class RenewalFixture: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var step = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let index = Self.lock.withLock { Self.step += 1; return Self.step }
        var url = request.url!
        var status = 200
        var body = ""
        switch (index, url.path) {
        case (1, "/User/loginconfirm.aspx"), (5, "/User/loginconfirm.aspx"), (9, "/User/loginconfirm.aspx"):
            status = 401
        case (2, "/user/prelogin.aspx"), (6, "/user/prelogin.aspx"):
            body = "authorized"
        case (3, "/User/loginconfirm.aspx"), (7, "/User/loginconfirm.aspx"):
            body = "parent.login_success(0)"
        case (4, "/ajax/authCourse.aspx"):
            body = "<html>login</html>"
        case (8, "/ajax/authCourse.aspx"):
            body = #"{"ret":0,"clist":[]}"#
        case (10, "/user/prelogin.aspx"):
            url = URL(string: "https://sso.sflep.com/idsvr/login.html")!
        default:
            Issue.record("Unexpected renewal step \(index)")
            status = 500
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func taskFieldsDoNotHideInvalidIDsOrDates() throws {
    func parse(_ id: Any, _ date: Any) throws -> WeLearnPendingTask {
        try WeLearnPendingTask.parse(CompatibilitySamples.pendingTask(id: id, deadline: date), cid: 1, name: "sample")
    }
    #expect(try parse("12", 1700000000000).deadline == parse(12, "2023-11-14T22:13:20Z").deadline)
    #expect(try parse(12, NSNull()).deadline == nil)
    for id: Any in [true, 1.5, "", NSNull(), Double(9007199254740992), NSDecimalNumber(string: "1.00000000000000001")] {
        #expect(throws: WUSTFailure.self) { try parse(id, "") }
    }
    #expect(throws: WUSTFailure.self) { try parse(12, "invalid") }
}

@Test func weLearnRequiredTaskFieldsPreserveTheirCause() throws {
    let cases: [(String, Any?, WUSTFailureReason)] = [
        ("TaskName", nil, .missing), ("TaskName", NSNull(), .null),
        ("TaskName", "  ", .format), ("TaskTypeName", 123, .type)
    ]
    for (field, value, reason) in cases {
        var row = CompatibilitySamples.pendingTask(id: 12, deadline: NSNull())
        row[field] = value
        #expect { try WeLearnPendingTask.parse(row, cid: 1, name: "sample") } throws: {
            ($0 as? WUSTFailure)?.fieldPath == ["list", field] && ($0 as? WUSTFailure)?.reason == reason
        }
    }
}
