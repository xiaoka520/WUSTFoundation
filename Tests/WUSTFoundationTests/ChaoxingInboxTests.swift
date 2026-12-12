import Foundation
import Testing
@testable import WUSTFoundation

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
    }

    @Test func numberedFanyaCallbackIsRestrictedToWUSTSSO() throws {
        let host = "whkjdx1.fanya.chaoxing.com"
        let callback = try #require(URL(string: "https://\(host)/sso/logindsso?example=1"))
        #expect(IPv4TunnelConnection.target("CONNECT \(host):443 HTTP/1.1") == host)
        #expect(ChaoxingInbox.permitsRedirect(to: callback))
        #expect(AuthServerNavigation.reachedService(ChaoxingInbox.entry, at: callback))
        #expect(!AuthServerNavigation.reachedService(SchoolLoginDestination.library.serviceURL, at: callback))
        for invalid in ["https://\(host)/", "https://\(host)/sso/logindsso/other",
                        "http://\(host)/sso/logindsso", "https://\(host):444/sso/logindsso",
                        "https://user@\(host)/sso/logindsso", "https://whkjdx2.fanya.chaoxing.com/sso/logindsso"] {
            let url = try #require(URL(string: invalid))
            #expect(!ChaoxingInbox.permitsRedirect(to: url))
            #expect(!AuthServerNavigation.reachedService(ChaoxingInbox.entry, at: url))
        }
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
        #expect(notices.map(\.title) == ["作业：新"])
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
    static func reset() { lock.withLock { responses = pages } }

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
        if body == "login" {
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
