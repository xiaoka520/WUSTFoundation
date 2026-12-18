import Foundation
import Testing
@testable import WUSTFoundation

struct ZhihuishuFlippedTests {
    private let course = ZhihuishuCourse(kind: .flipped, name: "Course", courseID: "8", recruitID: nil)

    @Test func readsBothListsWithVerifiedSessionAndPaginatesBeforeFiltering() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FlippedProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let value = #"{"userId":42,"uuid":"test-uuid"}"#.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let cookie = try #require(HTTPCookie(properties: [.name: "CASLOGC", .domain: ".zhihuishu.com",
                                                        .path: "/", .value: value, .secure: "TRUE"]))
        session.configuration.httpCookieStorage?.setCookie(cookie)
        let reader = ZHSFlippedLists(session: session)
        let tasks = try await reader.read(course, kind: .assignment)
        #expect(tasks.map(\.title) == ["Second"])
        #expect(tasks.first?.allowsLateSubmission == true)
        #expect(try await reader.read(course, kind: .exam).isEmpty)
    }

    @Test func rejectsMismatchedAccountsAndRepeatedPages() async throws {
        let data = Data(#"{"status":200,"rt":{"userId":42,"rowCount":2,"list":[{"homeworkId":4,"title":"A","courseId":8,"status":1}]}}"#.utf8)
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await ZHSFlippedLists.pages(course, kind: .exam, userID: "other") { _ in data }
        }
        await #expect(throws: ZhihuishuListFailure.noProgress) {
            try await ZHSFlippedLists.pages(course, kind: .exam, userID: "42") { _ in data }
        }
    }

    @Test func rejectsMalformedEmptyListAndWrongCourse() async throws {
        await #expect(throws: ZhihuishuListFailure.invalidTotal) {
            try await ZHSFlippedLists.pages(course, kind: .assignment, userID: "42") { _ in
                Data(#"{"status":"200","rt":{"userId":42,"list":[]}}"#.utf8)
            }
        }
        await #expect(throws: ZhihuishuListFailure.courseMismatch) {
            try await ZHSFlippedLists.pages(course, kind: .assignment, userID: "42") { _ in
                Data(#"{"status":"200","rt":{"userId":42,"rowCount":1,"list":[{"homeworkId":7,"title":"A","courseId":9,"status":1}]}}"#.utf8)
            }
        }
    }
}

private final class FlippedProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(request.httpMethod == "GET")
        #expect(fields["uuid"] == "test-uuid" && fields["courseId"] == "8")
        #expect(fields["pageSize"] == "20" && fields["completeTab"] == "0")
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://wenda.zhihuishu.com")
        let json: String
        switch (url.host, url.path, fields["pageIndex"]) {
        case ("hiexam-server.zhihuishu.com", "/zhsathome/homeworkUser/List", "1"):
            json = #"{"status":"200","rt":{"userId":42,"rowCount":2,"list":[{"homeworkId":1,"courseId":8,"title":"Done","status":5}]}}"#
        case ("hiexam-server.zhihuishu.com", "/zhsathome/homeworkUser/List", "2"):
            json = #"{"status":"200","rt":{"userId":42,"rowCount":2,"list":[{"homeworkId":2,"courseId":8,"title":"Second","status":1,"isHomeworkDelay":1}]}}"#
        case ("hike-examstu.zhihuishu.com", "/zhsathome/examStu/List", "1"):
            json = #"{"status":"200","rt":{"userId":42,"rowCount":null,"list":[]}}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
