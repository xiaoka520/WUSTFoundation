import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct ChaoxingInboxTests {
    @Test func deadlineInShanghai() throws {
        let notice = try #require(try ChaoxingAssignmentNotice(row: [
            "title": " 作业：《英语》朗读 ",
            "content": "<p>开始时间：2026-12-05 15:26</p><p>结束时间：&nbsp;2026-12-12 00:26</p>"
        ]))
        let deadline = try #require(ISO8601DateFormatter().date(from: "2026-12-11T16:26:00Z"))
        #expect(notice.deadline == deadline)
        #expect(!notice.isExpired(at: deadline.addingTimeInterval(-1)))
        #expect(notice.isExpired(at: deadline))
        #expect(notice.isExpired(at: deadline.addingTimeInterval(1)))
    }

    @Test func onlyFullWidthPrefixAndNoInventedDeadline() throws {
        for title in ["提醒作业：A", "作业:A", "考试：A"] {
            #expect(try ChaoxingAssignmentNotice(row: ["title": title, "content": "作业：A"]) == nil)
        }
        let notice = try #require(try ChaoxingAssignmentNotice(row: ["title": "作业：A", "content": "开始时间：2000-01-01 10:00"]))
        #expect(!notice.isExpired())
    }

    private func client() throws -> WUSTLoginClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InboxProtocol.self]
        return try WUSTLoginClient(username: "synthetic", sessionConfiguration: config, allowsIPv6: true)
    }

    @Test func renewAndContinuePastExpiredPage() async throws {
        InboxProtocol.responses.withLock { $0 = [
            (401, ""), (200, ""),
            (200, #"{"status":true,"notices":{"list":[{"title":"作业：旧","content":"结束时间：2000-01-01 10:00"}],"lastPage":false,"lastGetId":12}}"#),
            (200, #"{"status":1,"notices":{"list":[{"id":2,"title":"作业：新","content":"截止时间: 2099-01-01 10:00:30"},{"id":"2","title":"作业：新"},{"title":"课程公告"}],"lastPage":true}}"#)
        ] }
        let notices = try await client().fetchChaoxingAssignmentNotices()
        #expect(notices.map(\.title) == ["作业：新"])
        #expect(notices.first?.deadline != nil)
        #expect(InboxProtocol.responses.withLock { $0.isEmpty })
    }

    @Test func noRenewalLoop() async throws {
        InboxProtocol.responses.withLock { $0 = [(401, ""), (200, ""), (401, "")] }
        await #expect(throws: ChaoxingInboxError.authenticationRequired) {
            try await client().fetchChaoxingAssignmentNotices()
        }
    }

    @Test func repeatedCursorFails() async throws {
        let page = #"{"status":true,"notices":{"list":[{"title":"公告"}],"lastGetId":"same"}}"#
        InboxProtocol.responses.withLock { $0 = [(200, page), (200, page)] }
        await #expect(throws: ChaoxingInboxError.invalidResponse) {
            try await client().fetchChaoxingAssignmentNotices()
        }
    }
}

private final class InboxProtocol: URLProtocol, @unchecked Sendable {
    static let responses = Responses()

    final class Responses: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [(Int, String)] = []

        func withLock<T>(_ body: (inout [(Int, String)]) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&values)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (code, body) = Self.responses.withLock { $0.isEmpty ? (500, "") : $0.removeFirst() }
        let url = request.url!
        if code == 200 && body.isEmpty {
            #expect(url.absoluteString == "https://fysso.chaoxing.com/cassso/whkjdx")
        } else {
            #expect(url.absoluteString == "https://notice.chaoxing.com/pc/notice/getNoticeList")
            #expect(request.httpMethod == "POST")
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
