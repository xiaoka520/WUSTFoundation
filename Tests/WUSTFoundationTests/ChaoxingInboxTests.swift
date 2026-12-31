import Foundation
import Testing
@testable import WUSTFoundation
@Suite(.serialized)
struct ChaoxingInboxTests {
    @Test func invalidCourseProgressCannotBecomeEmptyHomework() throws {
        let course = ChaoxingCourse(name: "课程", course: "1", clazz: "2", cpi: "3", entry: URL(string: "https://example.invalid")!)
        for progress in ["0/?/0", "0//0", "2/1", "1/-1"] {
            let html = "<div class='work-progress-box'><span>\(progress)</span></div>"
            #expect(throws: ChaoxingCourseError.invalidPagination) { try course.homework(html, reference: Date()) }
        }
        let cases: [(String, WUSTFailureReason, [String])] = [
            (#"{"status":true}"#, .missing, ["data"]),
            (#"{"status":true,"data":null}"#, .null, ["data"]),
            (#"{"status":true,"data":{"activeList":{}}}"#, .type, ["data", "activeList"]),
            (#"{"status":true,"data":{"activeList":[{"type":77,"nameOne":42,"nameFour":"other"}]}}"#, .type, ["data", "activeList", "nameOne"])
        ]
        for (json, reason, path) in cases {
            #expect { try course.tasks(Data(json.utf8), icon: .aiPractice) } throws: {
                ($0 as? WUSTFailure)?.reason == reason && ($0 as? WUSTFailure)?.fieldPath == path
            }
        }
    }
    @Test func deadlineInShanghai() throws {
        let notice = try #require(try ChaoxingAssignmentNotice(row: [
            "title": " 作业：《英语》朗读 ",
            "content": "<p>开始时间：2026-12-05 15:26</p><p>结束时间：&nbsp;2026-12-12 00:26</p>"
        ]))
        let deadline = try #require(ISO8601DateFormatter().date(from: "2026-12-11T16:26:00Z"))
        let reading = try #require(try ChaoxingAssignmentNotice(row: [
            "title": "作业:英语朗读 5-5", "content": "结束时间：2026-12-19 00:23"
        ]))
        #expect(reading.title == "作业:英语朗读 5-5")
        #expect(!reading.isExpired(at: deadline))
        #expect(reading.deadline == ISO8601DateFormatter().date(from: "2026-12-18T16:23:00Z"))
        #expect(notice.deadline == deadline)
        #expect(!notice.isExpired(at: deadline.addingTimeInterval(-1)))
        #expect(notice.isExpired(at: deadline))
    }
    @Test func wustSSORoutesAndCookieScope() throws {
        let policy = AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: ChaoxingInbox.entry)
        let host = "whkjdx1.fanya.chaoxing.com"
        for route in ["fysso.chaoxing.com/cassso/whkjdx", "\(host)/sso/logindsso",
                      "passport2.chaoxing.com/v2/loginfanya", "\(host)/login/auth",
                      "mh.chaoxing.com/cookie/cname", "whkjdx.fanya.chaoxing.com/"] {
            let url = try #require(URL(string: "https://\(route)?example=1"))
            let name = try #require(url.host)
            #expect(IPv4TunnelConnection.target("CONNECT \(name):443 HTTP/1.1") == name)
            #expect(policy.permits(URLRequest(url: url)))
            #expect(ChaoxingInbox.permitsRedirect(to: url))
            #expect(AuthServerNavigation.reachedService(ChaoxingInbox.entry, at: url) == (name != "passport2.chaoxing.com"))
            #expect(!AuthServerNavigation.reachedService(SchoolLoginDestination.library.serviceURL, at: url))
        }
        for invalid in ["https://\(host)/", "https://\(host)/sso/logindsso/other",
                        "http://\(host)/sso/logindsso", "https://\(host):444/sso/logindsso",
                        "https://user@\(host)/sso/logindsso", "https://whkjdx2.fanya.chaoxing.com/sso/logindsso",
                        "https://mh.chaoxing.com/cookie/other", "https://mh.chaoxing.com/cookie/cname/extra",
                        "https://\(host)/login/other", "https://passport2.chaoxing.com/login"] {
            let url = try #require(URL(string: invalid))
            #expect(!policy.permits(URLRequest(url: url)))
            #expect(!ChaoxingInbox.permitsRedirect(to: url))
            #expect(!AuthServerNavigation.reachedService(ChaoxingInbox.entry, at: url))
        }
        let bridge = try #require(URL(string: "https://mh.chaoxing.com/cookie/cname"))
        let foreign = try #require(URL(string: "https://example.org/cookie/cname"))
        #expect(!policy.permits(URLRequest(url: foreign), from: bridge))
        let source = try #require(URLSessionConfiguration.ephemeral.httpCookieStorage)
        let target = try #require(URLSessionConfiguration.ephemeral.httpCookieStorage)
        for (domain, name, path) in [(".chaoxing.com", "shared", "/"), ("mh.chaoxing.com", "bridge", "/cookie"),
                                     ("mh.chaoxing.com", "unrelated", "/other"), ("example.org", "foreign", "/")] {
            let cookie = try #require(HTTPCookie(properties: [.domain: domain, .name: name, .value: "test",
                                                              .path: path, .secure: "TRUE"]))
            source.setCookie(cookie)
        }
        ChaoxingInbox.copySessionCookies(from: source, to: target)
        #expect(target.cookies?.map(\.name).sorted() == ["bridge", "shared"])
        #expect(target.cookies(for: ChaoxingInbox.list)?.map(\.name) == ["shared"])
    }
    @Test func pageDiagnosticsNeverIncludeValues() throws {
        var seen: Set<String> = ["private-cursor"]
        let cases: [(String, ChaoxingInboxResponseIssue.Reason, String)] = [
            ("  <html>private-body</html>", .html, "string"),
            ("{", .invalidJSON, "string"),
            ("[]", .invalidRoot, "array"),
            ("{}", .missingStatus, "missing"),
            (#"{"status":null}"#, .invalidStatus, "null"),
            (#"{"status":true,"notices":[]}"#, .invalidNotices, "array"),
            (#"{"status":true,"notices":{"list":null}}"#, .invalidList, "null"),
            (#"{"status":true,"notices":{"list":["private-body"]}}"#, .invalidRow, "string"),
            (#"{"status":true,"notices":{"list":[{}],"lastPage":false}}"#, .missingCursor, "missing"),
            (#"{"status":true,"notices":{"list":[{}],"lastGetId":true}}"#, .invalidCursor, "boolean"),
            (#"{"status":true,"notices":{"list":[{}],"lastGetId":"private-cursor"}}"#, .repeatedCursor, "string")
        ]
        for (body, reason, type) in cases {
            let expected = ChaoxingInboxError.response(.init(page: 2, httpStatus: 200, reason: reason, valueType: type))
            let failure = WUSTOperation.inbox.failure(for: expected)
            #expect(failure.inboxReason == reason && failure.inboxPage == 2)
            #expect(failure.diagnosticCopy.inboxReason == reason && !failure.fieldPath.isEmpty)
            #expect(!String(reflecting: failure).contains("private-"))
            #expect(throws: expected) {
                try ChaoxingInboxPage(data: Data(body.utf8), httpStatus: 200, page: 2, seen: &seen)
            }
        }
        let wrapped = #"{"status":" TRUE ","notices":{"list":"[{}]","lastPage":"True"}}"#
        let terminal = try ChaoxingInboxPage(data: Data(wrapped.utf8), httpStatus: 200, page: 2, seen: &seen)
        #expect(terminal.rows.count == 1 && terminal.next == nil)
    }
    @Test func missingContinuationRetainsValidatedPagesOnly() async throws {
        let client = try WUSTLoginClient(username: "synthetic", sessionConfiguration: Self.configuration(), allowsIPv6: true)
        let first = #"{"status":true,"notices":{"list":[{"id":1,"title":"作业：练习10"}],"lastGetId":10}}"#
        let second = #"{"status":1,"notices":{"list":[{"id":1,"title":"作业：练习10"},{"id":2,"title":"作业：练习2"},{"title":"作业：旧","content":"结束时间：2000-01-01 10:00"}],"lastGetId":20}}"#
        let tail = #"{"status":true}"#
        let ambiguous = #"{"status":true,"message":"unknown"}"#
        let issue = ChaoxingInboxResponseIssue(page: 3, httpStatus: 200, reason: .invalidNotices, valueType: "missing")
        InboxProtocol.reset([first, second, ambiguous])
        let partial = try await client.fetchChaoxingAssignmentResult()
        #expect(partial.notices.map(\.title) == ["作业：练习2", "作业：练习10"])
        #expect(partial.incompleteReason == issue)
        InboxProtocol.reset([first, second, ambiguous])
        await #expect { try await client.fetchChaoxingAssignmentNotices() } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.code == .missing && failure.inboxPage == 3 && failure.inboxReason == .invalidNotices
        }
        InboxProtocol.reset([first, #"{"status":true,"notices":{"list":[]}}"#])
        let complete = try await client.fetchChaoxingAssignmentResult()
        #expect(complete.incompleteReason == nil && complete.notices.count == 1)
        let padding = Array(repeating: #"{"title":"提醒作业:不匹配"}"#, count: 16).joined(separator: ",")
        let page1 = #"{"status":1,"notices":{"list":[{"title":"作业:英语朗读 5-5"},{"title":"作业：练习"},{"title":"作业 :其他"},{"title":"作业:旧","content":"结束时间：2000-01-01 00:00"},\#(padding)],"lastPage":0,"lastGetId":10}}"#
        let page2 = #"{"status":1,"notices":{"list":[{"title":"作业:第二页"},\#(padding)],"lastPage":0,"lastGetId":20}}"#
        InboxProtocol.reset([page1, page2, tail])
        let result = try await client.fetchChaoxingAssignmentResult()
        #expect(result.incompleteReason == nil)
        #expect(result.notices.map(\.title) == ["作业:第二页", "作业：练习", "作业:英语朗读 5-5"])
        let expected: [WUSTErrorCode] = [.missing, .denied, .inconsistent, .null, .type]
        for (index, pages) in [[tail], [first, #"{"status":false}"#], [first, first],
                      [first, #"{"status":true,"notices":null}"#], [first, #"{"status":true,"notices":[]}"#]].enumerated() {
            InboxProtocol.reset(pages)
            await #expect { try await client.fetchChaoxingAssignmentResult() } throws: {
                ($0 as? WUSTFailure)?.code == expected[index]
            }
        }
    }
    @Test func prepareOnlyVisitsSSO() async throws {
        let client = try WUSTLoginClient(username: "synthetic", sessionConfiguration: Self.configuration(), allowsIPv6: true)
        InboxProtocol.reset(["login", "landing"])
        await #expect { try await client.prepareChaoxingSession() } throws: { ($0 as? WUSTFailure)?.code == .siteLogin }
        try await client.prepareChaoxingSession()
    }
    @Test func renewAndContinuePastExpiredPage() async throws {
        InboxProtocol.reset()
        let config = Self.configuration()
        let client = try WUSTLoginClient(username: "synthetic", sessionConfiguration: config, allowsIPv6: true)
        let notices = try await client.fetchChaoxingAssignmentNotices { destination in
            #expect(destination == .chaoxing)
            #expect(AuthServerNavigation.reachedService(destination.serviceURL, at: URL(string: "https://whkjdx.fanya.chaoxing.com/")))
            return try WUSTLoginClient(username: "synthetic", sessionConfiguration: Self.configuration(), allowsIPv6: true)
        }
        #expect(notices.map(\.title) == ["作业：新", "作业:A"])
    }
}
private extension ChaoxingInboxTests {
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InboxProtocol.self]
        return config
    }
}
private final class InboxProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [(Int, String)] = []
    static func reset(_ bodies: [String]? = nil) {
        lock.withLock { responses = bodies?.map { (200, $0) } ?? pages }
    }
    private static let pages = [
        (401, ""), (200, "login"),
        (200, #"{"status":true,"notices":{"list":[{"title":"作业：旧","content":"结束时间：2000-01-01 10:00"}],"lastPage":false,"lastGetId":12}}"#),
        (200, #"{"status":1,"notices":{"list":[{"id":2,"title":"作业：新"},{"id":"2","title":"作业：新"},{"title":"提醒作业：A"},{"title":"作业:A"}],"lastPage":true}}"#)
    ]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (code, body) = Self.lock.withLock { Self.responses.isEmpty ? (500, "") : Self.responses.removeFirst() }
        let url = request.url!
        if body == "login" || body == "landing" {
            #expect(url.absoluteString == "https://fysso.chaoxing.com/cassso/whkjdx")
        } else {
            #expect(url.absoluteString == "https://notice.chaoxing.com/pc/notice/getNoticeList")
            #expect(request.httpMethod == "POST")
        }
        let final = body == "login" ? URL(string: "https://auth.wust.edu.cn/authserver/login")! : url
        let response = HTTPURLResponse(url: final, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body == "login" ? "<form id='pwdFromId'></form>" : body).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
extension ChaoxingInboxTests {
    @Test func courseTitleBeatsCover() throws {
        let link = "https://mooc1.chaoxing.com/visit/stucoursemiddle?courseid=1&amp;clazzid=2&amp;cpi=3"
        let courses = try ChaoxingCourse.parse("""
        <a href="\(link)"><img src="cover.jpg"><span>课程已结束</span></a>
        <h3><a href="\(link)">跟我学写字</a></h3>
        """)
        #expect(courses.map(\.name) == ["跟我学写字"])
        let data = Data(#"{"status":true,"data":[{"title":"期末考试","taskStatus":1}]}"#.utf8)
        let exam = try #require(try courses.first?.tasks(data, icon: .exam).first)
        #expect(exam.courseName == "跟我学写字")
        #expect(exam.title == "期末考试")
    }
    @Test func courseTaskGroups() async throws {
        let html = """
        <h3><a href="https://mooc1.chaoxing.com/visit/stucoursemiddle?courseid=1&amp;clazzid=2&amp;cpi=3">英语</a></h3>
        """
        #expect(throws: ChaoxingCourseError.invalidClassID) {
            try ChaoxingCourse.parse(html.replacingOccurrences(of: "clazzid=2", with: "clazzid=x"))
        }
        let course = try #require(try ChaoxingCourse.parse(html).first)
        let now = Date(timeIntervalSince1970: 1_000)
        let list = try #require(URL(string: "https://mooc1.chaoxing.com/mooc2/work/list?enc=test"))
        func page(_ number: Int) throws -> ChaoxingCourse.HomeworkPage {
            let item = """
            <li><div class="icon-zy"></div><div class="right-content">
            <p class="overHidden2 fl">朗读（5-5）</p><p class="status fl">未交</p></div>
            <div class="time notOver">剩余146小时53分钟</div></li>
            """
            let rows = number == 1 ? item : ""
            let history = String(repeating: "<li>已完成</li>", count: number == 3 ? 1 : number == 1 ? 11 : 12)
            return try course.homework("""
            <div class="work-progress-box"><span>24/25</span></div>
            <div class="bottomList"><ul>\(rows)\(history)</ul></div>
            <input id="courseId" value="1"><input id="classId" value="2"><input id="cpi" value="3">
            <input id="enc" value="sample\(number)"><input id="status" value="0"><input id="topicId" value="">
            <script>init({ nowPage : \(number), pageNum : 3, });</script>
            """, reference: now)
        }
        let work = try await ChaoxingCourses.homeworkPages(list) { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let index = query?.first { $0.name == "pageNum" }?.value.flatMap(Int.init) ?? 1
            if index > 1 {
                #expect(url.path == "/mooc-ans/mooc2/work/list")
                #expect(url.query == "courseId=1&classId=2&cpi=3&enc=sample\(index - 1)&status=0&pageNum=\(index)&topicId=")
            }
            return try page(index)
        }
        let short = try await ChaoxingCourses.homeworkPages(list) { _ in try page(1) }
        #expect(short.issue == .invalidPagination && short.tasks == work.tasks)
        let ai = #"{"status":true,"data":{"activeList":[{"type":77,"nameOne":"对话10"},{"type":77,"nameOne":"对话2"},{"type":1,"nameOne":"签到"}]}}"#
        let exam = #"{"status":true,"data":[{"title":"考试10","endTime":2000000},{"title":"考试2","endTime":2000000},{"title":"考试3","endTime":1500000},{"title":"过期","endTime":1000000}]}"#
        #expect(work.issue == nil)
        let tasks = try work.tasks + course.tasks(Data(ai.utf8), icon: .aiPractice) + course.tasks(Data(exam.utf8), icon: .exam)
        let result = ChaoxingCourseTasks(tasks, missing: [], now: now)
        #expect(result.exams.map(\.title) == ["考试3", "考试2", "考试10"])
        #expect(result.assignments.map(\.title) == ["朗读（5-5）", "对话2", "对话10"])
        #expect(result.assignments.first?.deadline == now.addingTimeInterval(528780))
    }
}
