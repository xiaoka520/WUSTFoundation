import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct CampusShuttleTests {
    @Test(arguments: [0, 4])
    func missingPortalSessionUsesOfficialSSOAndNewPortalToken(_ mode: Int) async throws {
        ShuttleProtocol.state.reset(mode: mode)
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let schedule = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(schedule.departures.count == 1)
        #expect(schedule.departures[0].departureTime == "08:00")
        #expect(ShuttleProtocol.state.entries() == 1)
        _ = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(ShuttleProtocol.state.entries() == 1)
    }

    @Test(arguments: [1, 2, 3])
    func failuresRemainDistinctAndRecoveryIsBounded(_ mode: Int) async throws {
        ShuttleProtocol.state.reset(mode: mode)
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let expected: CampusShuttleError = mode == 1 ? .authenticationRequired : mode == 2 ? .invalidResponse : .invalidSchedule
        await #expect(throws: expected) { try await CampusShuttleService().fetchSchedule(using: session) }
        #expect(ShuttleProtocol.state.entries() == 1)
    }

    @Test func redirectPolicyDoesNotForwardBodiesOrUseForeignHosts() {
        let policy = PortalSSORedirectDelegate()
        #expect(policy.permits(URLRequest(url: URL(string: "https://auth.wust.edu.cn/authserver/login")!)))
        #expect(policy.permits(URLRequest(url: CampusShuttle.scheduleURL)))
        for url in ["http://portaltest.wust.edu.cn/", "https://portal.wust.edu.cn/", "https://foreign.invalid/", "https://secret@portaltest.wust.edu.cn/", "https://portaltest.wust.edu.cn:444/"] {
            #expect(!policy.permits(URLRequest(url: URL(string: url)!)))
        }
        var request = URLRequest(url: CampusShuttle.portalURL)
        request.httpMethod = "POST"
        #expect(!policy.permits(request))
    }
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShuttleProtocol.self]
        ShuttleProtocol.state.setStorage(configuration.httpCookieStorage)
        return URLSession(configuration: configuration)
    }
}

private final class ShuttleProtocol: URLProtocol, @unchecked Sendable {
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (status, body, url, headers) = Self.state.respond(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: HTTPCookieStorage?
        func setStorage(_ storage: HTTPCookieStorage?) { lock.withLock { self.storage = storage } }
        private var count = 0
        private var mode = 0
        func reset(mode: Int) { lock.withLock { self.mode = mode; count = 0 } }
        func entries() -> Int { lock.withLock { count } }
        func respond(_ request: URLRequest) -> (Int, String, URL, [String: String]) {
            lock.lock(); defer { lock.unlock() }
            let url = request.url!
            #expect(url.host == "portaltest.wust.edu.cn")
            let headers = ["Content-Type": "application/json"]
            if url.path == "/auth" {
                count += 1
                #expect(request.httpMethod == "GET")
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "https://portaltest.wust.edu.cn/#/xcxq")
                if mode == 1 { return (200, "<form>login</form>", URL(string: "https://auth.wust.edu.cn/authserver/login")!, ["Content-Type": "text/html"]) }
                storage?.setCookie(HTTPCookie(properties: [.domain: "portaltest.wust.edu.cn", .path: "/", .name: "tokenId", .value: "synthetic-token", .secure: "TRUE"])!)
                return (200, "<html>portal</html>", CampusShuttle.portalURL, ["Set-Cookie": "tokenId=synthetic-token; Path=/; Secure", "Content-Type": "text/html"])
            }
            if url.path == "/tryLoginUserInfo" {
                guard count > 0 else { return (401, "{}", url, headers) }
                #expect(request.value(forHTTPHeaderField: "Origin") == "https://portaltest.wust.edu.cn")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "synthetic-token")
                if mode == 2 { return (200, "not json", url, headers) }
                let profile = mode == 4
                    ? #"{"meta":{"success":true,"statusCode":200},"data":{"userId":"synthetic-user"}}"#
                    : #"{"meta":{"success":true,"statusCode":200},"data":{"userId":"synthetic-user","tokenId":"synthetic-profile-token","accessToken":"legacy-token"}}"#
                return (200, profile, url, headers)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == (mode == 4 ? "synthetic-token" : "synthetic-profile-token"))
            let html = mode == 3 ? "<div>changed layout</div>" : "<table><tr><td>日期</td><td>起点</td><td>终点</td><td>发车时间</td><td>行车线路</td></tr><tr><td>工作日</td><td>示例起点</td><td>示例终点</td><td>08:00</td><td>示例路线</td></tr></table>"
            let data = try! JSONSerialization.data(withJSONObject: ["meta": ["success": true, "statusCode": 200], "data": ["contentDisplay": ["html": html]]])
            return (200, String(decoding: data, as: UTF8.self), url, headers)
        }
    }
}
