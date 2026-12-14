import Foundation
import Testing
@testable import WUSTFoundation

struct WeLearnClientTests {
    @Test func appleCallbackIsBoundToOneSession() async throws {
        let client = WeLearnClient(appleProtocols: [WeLearnFixture.self])
        let start = try await client.beginApple()
        #expect(start.host == "sso.sflep.com" && start.path == "/idsvr/external/challenge")
        #expect(start.query?.contains("scheme=Apple") == true)
        let callback = URL(string: "https://welearn.sflep.com/signin-sflep?code=test&state=fixture")!
        await #expect(throws: WeLearnLoginError.invalidResponse) {
            try await client.completeApple(URL(string: callback.absoluteString + "changed")!)
        }
        _ = try await client.beginApple()
        try await client.completeApple(callback)
        await #expect(throws: WeLearnLoginError.invalidStep) { try await client.completeApple(callback) }
    }

    @Test func onlyUnfinishedTasks() async throws {
        let client = WeLearnClient(appleProtocols: [WeLearnFixture.self])
        let tasks = try await client.pendingTasks()
        #expect(tasks.map(\.id) == ["11:123"])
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
        await #expect(throws: WeLearnLoginError.invalidResponse) {
            try await client.login(password: "sample")
        }
    }

    @Test func verificationSteps() async throws {
        let client = try WeLearnClient(account: "example@example.invalid", protocols: [WeLearnFixture.self])
        await #expect(throws: WeLearnLoginError.invalidStep) { try await client.sendSMS() }
        #expect(try await client.login(password: "sample") == .imageRequired)
        #expect(try await client.loadCaptcha() == Data([1, 2, 3]))
        #expect(try await client.login(password: "sample", imageCode: "Ab12") == .smsRequired)
        try await client.sendSMS()
        #expect(try await client.verifySMS(code: "123456") == .authenticated)
        try await client.clearSession()
        await #expect(throws: WeLearnLoginError.invalidStep) { try await client.verifySMS(code: "123456") }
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
            response = #"{"ret":0,"clist":[{"cid":11,"name":"English","taskcount":1},{"cid":12,"taskcount":0}]}"#
        case "/student/course_info.aspx":
            #expect(url.query == "cid=11")
            response = "action=gettasklist&cid=11&classid=22&uid=33&s="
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
