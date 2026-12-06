import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct LibrarySSOTests {
    @Test func serviceKeepsExplicitPortAndNormalSSOIsValidatedByStatistics() async throws {
        let session = makeSession(mode: 0)
        defer { session.invalidateAndCancel() }
        let stats = try await LibraryService().withLibraryCookie(using: session) { cookie in
            try await LibraryService().fetchStatistics(cookie: cookie, using: session)
        }
        #expect(stats.loanCount == 0)
        #expect(LibraryProtocol.state.logins() == 1)
    }
    @Test func expiredLibraryCookieRecoversOnce() async throws {
        let session = makeSession(mode: 0)
        session.configuration.httpCookieStorage?.setCookie(HTTPCookie(properties: [.domain: "libsys.wust.edu.cn", .path: "/", .name: "synthetic", .value: "expired"])!)
        defer { session.invalidateAndCancel() }
        _ = try await LibraryService().withLibraryCookie(using: session) { cookie in
            try await LibraryService().fetchStatistics(cookie: cookie, using: session)
        }
        #expect(LibraryProtocol.state.logins() == 1)
    }
    @Test(arguments: [1, 2, 3, 4])
    func failureIsExplicitAndDoesNotLoop(_ mode: Int) async throws {
        let session = makeSession(mode: mode)
        defer { session.invalidateAndCancel() }
        let expected: LibraryError = mode == 4 ? .casServiceNotRegistered : mode == 3 ? .unexpectedStatusCode(403) : .authenticationRequired
        await #expect(throws: expected) {
            try await LibraryService().withLibraryCookie(using: session) { cookie in
                try await LibraryService().fetchStatistics(cookie: cookie, using: session)
            }
        }
        #expect(LibraryProtocol.state.logins() == 1)
    }
    @Test func redirectsCannotForwardCredentialsToForeignOrInsecureSites() {
        let policy = LibrarySSORedirectDelegate()
        #expect(policy.permits(URLRequest(url: LibraryAuthentication.serviceURL)))
        for url in ["http://libsys.wust.edu.cn/", "https://foreign.invalid/", "https://secret@libsys.wust.edu.cn/"] {
            #expect(!policy.permits(URLRequest(url: URL(string: url)!)))
        }
    }
    @Test func paginationRejectsInconsistentCountsWithoutOverflow() throws {
        let parser = LibraryPageParser()
        func page(_ count: Int, total: Int, pages: Int) -> LibraryJSONValue {
            .object([
                "items": .array(Array(repeating: .string("item"), count: count)),
                "currentPage": .integer(1), "pageSize": .integer(2),
                "totalPage": .integer(Int64(pages)), "total": .integer(Int64(total))
            ])
        }
        #expect(try parser.parse(page(0, total: 0, pages: 1), requestedPage: 1, requestedSize: 2).totalItems == 0)
        #expect(try parser.parse(page(2, total: Int.max, pages: Int.max / 2 + 1), requestedPage: 1, requestedSize: 2).totalItems == Int.max)
        for malformed in [page(3, total: 3, pages: 2), page(1, total: 3, pages: 2), page(1, total: 0, pages: 1)] {
            #expect(throws: LibraryError.invalidPayload) {
                try parser.parse(malformed, requestedPage: 1, requestedSize: 2)
            }
        }
    }

    private func makeSession(mode: Int) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LibraryProtocol.self]
        LibraryProtocol.state.reset(mode, storage: config.httpCookieStorage!)
        return URLSession(configuration: config)
    }
}
private final class LibraryProtocol: URLProtocol, @unchecked Sendable {
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (url, status, text) = Self.state.response(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var mode = 0
        private var storage: HTTPCookieStorage?
        func reset(_ mode: Int, storage: HTTPCookieStorage) { lock.withLock { self.mode = mode; self.storage = storage; count = 0 } }
        func logins() -> Int { lock.withLock { count } }
        func response(_ request: URLRequest) -> (URL, Int, String) {
            lock.lock(); defer { lock.unlock() }
            let url = request.url!
            if url.host == "auth.wust.edu.cn" {
                count += 1
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "https://libsys.wust.edu.cn:443/meta-local/opac/cas/rosetta")
                if mode == 1 { return (url, 200, "<form id='pwdFromId'></form>") }
                if mode == 4 { return (url, 200, "<title>应用未注册</title>") }
                storage?.setCookie(HTTPCookie(properties: [.domain: "libsys.wust.edu.cn", .path: "/", .name: "synthetic", .value: "fresh", .secure: "TRUE"])!)
                return (LibraryAuthentication.serviceURL, 200, "")
            }
            if mode == 3 { return (url, 403, "") }
            if mode == 2 || request.value(forHTTPHeaderField: "Cookie")?.contains("fresh") != true { return (url, 401, "") }
            return (url, 200, #"{"loanCount":0,"expireCount":0}"#)
        }
    }
}
