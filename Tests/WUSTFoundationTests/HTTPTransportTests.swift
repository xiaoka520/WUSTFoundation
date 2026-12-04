import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct HTTPTransportTests {
    private func session(failures: Int = 0, status: Int = 200) -> URLSession {
        NetworkProtocol.state.reset(failures: failures, status: status)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NetworkProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func defaultNeverReplaysAndReadOnlyPOSTRetriesOnce() async throws {
        let url = URL(string: "https://example.invalid/query")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let mutation = session(failures: 1)
        defer { mutation.invalidateAndCancel() }
        await #expect(throws: URLError.self) { try await HTTPTransport().send(request, using: mutation) }
        #expect(NetworkProtocol.state.count == 1)
        let read = session(failures: 1)
        defer { read.invalidateAndCancel() }
        let result = try await HTTPTransport().send(request, using: read, replay: .readOnly)
        #expect(result.http.statusCode == 200)
        #expect(NetworkProtocol.state.count == 2)
    }

    @Test func readOnlyRetryIsBoundedAndCancellationDoesNotSend() async throws {
        let session = session(failures: 10)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://example.invalid/query")!)
        await #expect(throws: URLError.self) { try await HTTPTransport().send(request, using: session, replay: .readOnly) }
        #expect(NetworkProtocol.state.count == 2)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await HTTPTransport().send(request, using: session, replay: .readOnly)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(NetworkProtocol.state.count == 2)
    }

    @Test func statusAndRedirectValidationAreBusinessSelectable() throws {
        let original = URL(string: "https://example.invalid/a")!
        let final = URL(string: "https://example.invalid/b")!
        let result = HTTPResponse(data: Data(), http: HTTPURLResponse(url: final, statusCode: 206, httpVersion: nil, headerFields: nil)!, url: final)
        try result.validate(statuses: 200..<300, redirect: .sameOrigin, requestedURL: original)
        #expect(throws: HTTPError.unacceptableStatus(206)) { try result.validate(requestedURL: original) }
        #expect(throws: HTTPError.unexpectedRedirect) {
            try result.validate(statuses: 200..<300, redirect: .sameResource, requestedURL: original)
        }
    }

    @Test func responseLimitAndServerErrorsDoNotReplay() async throws {
        let session = session(status: 503)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://example.invalid/query")!)
        let result = try await HTTPTransport().send(request, using: session, replay: .readOnly)
        #expect(result.http.statusCode == 503)
        #expect(NetworkProtocol.state.count == 1)
        await #expect(throws: HTTPError.responseTooLarge) {
            try await HTTPTransport().send(request, using: session, maximumResponseBytes: 2)
        }
    }

    @Test func siteConfigurationDoesNotOwnOrShareAccountCookies() {
        let site = SiteConfiguration(headers: ["User-Agent": "test-app"], usesSessionCookies: false)
        let url = URL(string: "https://example.invalid/")!
        let first = site.request(url: url, cookie: "account=one")
        let second = site.request(url: url)
        #expect(first.value(forHTTPHeaderField: "Cookie") == "account=one")
        #expect(second.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(!first.httpShouldHandleCookies)
        #expect(second.value(forHTTPHeaderField: "User-Agent") == "test-app")
    }
}

private final class NetworkProtocol: URLProtocol, @unchecked Sendable {
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let result = Self.state.next()
        if result.fail {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: result.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("body".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var failures = 0
        private var status = 200
        private var requests = 0
        var count: Int { lock.withLock { requests } }
        func reset(failures: Int, status: Int) { lock.withLock { self.failures = failures; self.status = status; requests = 0 } }
        func next() -> (fail: Bool, status: Int) {
            lock.withLock { requests += 1; return (requests <= failures, status) }
        }
    }
}
