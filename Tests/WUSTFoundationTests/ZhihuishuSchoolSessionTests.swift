import Foundation
import Testing
@testable import WUSTFoundation

struct ZhihuishuSchoolSessionTests {
    @Test func silentRestoreConfirmsStatusWithoutSubmittingCredentials() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let cookie = try #require(HTTPCookie(properties: [.name: "synthetic-session", .value: "synthetic-token",
            .domain: ".zhihuishu.com", .path: "/", .secure: "TRUE"]))
        let snapshot = ZhihuishuSessionSnapshot(studentID: "synthetic-student", cookies: [.init(cookie)])
        let encoded = try JSONEncoder().encode(snapshot)
        #expect(try await fixture.client.restoreSession(JSONDecoder().decode(ZhihuishuSessionSnapshot.self, from: encoded)))
        #expect(fixture.requests().map { $0.url!.path } == ["/zhsuser/login/isLogin"])
        let exported = try await fixture.client.sessionSnapshot()
        #expect(exported.studentID == "synthetic-student")
        #expect(exported.cookies.contains { $0.name == "synthetic-session" })
    }

    @Test func staleSessionIsNotReportedAsLoggedIn() async throws {
        let fixture = try Fixture(signedIn: false)
        defer { fixture.close() }
        let cookie = try #require(HTTPCookie(properties: [.name: "synthetic-session", .value: "synthetic",
            .domain: ".zhihuishu.com", .path: "/"]))
        let snapshot = ZhihuishuSessionSnapshot(studentID: "synthetic-student", cookies: [.init(cookie)])
        #expect(try await !fixture.client.restoreSession(snapshot))
        #expect(fixture.requests().count == 1)
    }

    @Test func wrongAccountExpiredAndForeignCookiesCannotRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await #expect(throws: ZhihuishuLoginError.invalidInput) {
            try await fixture.client.restoreSession(.init(studentID: "another-account", cookies: []))
        }
        let expired = try #require(HTTPCookie(properties: [.name: "old", .value: "synthetic",
            .domain: ".zhihuishu.com", .path: "/", .expires: Date().addingTimeInterval(-60)]))
        let foreign = try #require(HTTPCookie(properties: [.name: "foreign", .value: "synthetic",
            .domain: ".zhihuishu.com.attacker.test", .path: "/"]))
        #expect(try await !fixture.client.restoreSession(.init(studentID: "synthetic-student", cookies: [.init(expired), .init(foreign)])))
        #expect(fixture.requests().isEmpty)
    }
}

private struct Fixture {
    let id = UUID().uuidString
    let client: ZhihuishuSchoolSession
    let config = URLSessionConfiguration.ephemeral
    init(signedIn: Bool = true) throws {
        config.protocolClasses = [ZhihuishuProtocol.self]
        config.httpAdditionalHeaders = ["X-Zhihuishu-Test": id]
        ZhihuishuProtocol.register(id, signedIn: signedIn)
        client = try ZhihuishuSchoolSession(studentID: "synthetic-student", sessionConfiguration: config)
    }
    func requests() -> [URLRequest] { ZhihuishuProtocol.requests(id) }
    func close() {
        ZhihuishuProtocol.remove(id)
    }
}

private final class ZhihuishuProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        let signedIn: Bool
        var requests: [URLRequest] = []
    }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var states: [String: State] = [:]
    static func register(_ id: String, signedIn: Bool) {
        lock.lock(); defer { lock.unlock() }
        states[id] = State(signedIn: signedIn)
    }
    static func requests(_ id: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }; return states[id]?.requests ?? []
    }
    static func remove(_ id: String) { lock.lock(); defer { lock.unlock() }; states[id] = nil }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let (response, data) = Self.reply(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    private static func reply(_ request: URLRequest) -> (HTTPURLResponse, Data)? {
        lock.lock(); defer { lock.unlock() }
        guard let id = request.value(forHTTPHeaderField: "X-Zhihuishu-Test"), var state = states[id], let url = request.url else { return nil }
        state.requests.append(request); states[id] = state
        guard url.path == "/zhsuser/login/isLogin" else { return nil }
        let object = ["rt": state.signedIn]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return (response, data)
    }
}
