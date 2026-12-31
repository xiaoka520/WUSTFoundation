import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct HTTPTransportTests {
    private func session(failures: Int = 0, status: Int = 200, redirect: URL? = nil,
                         headers: [String: String]? = nil) -> URLSession {
        NetworkProtocol.state.reset(failures: failures, status: status, redirect: redirect, headers: headers)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NetworkProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func retryAfterRespectsReadBudgetAndNeverReplaysMutations() async throws {
        let url = URL(string: "https://example.invalid/query")!
        let request = URLRequest(url: url)
        let http = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil,
                                   headerFields: ["Retry-After": "Thu, 01 Jan 1970 00:00:03 GMT"])!
        #expect(RequestReplayPolicy.readOnly.retryDelay(for: http, now: Date(timeIntervalSince1970: 1)) == 2)
        for (policy, value, count) in [(RequestReplayPolicy.readOnly, "0", 2), (.never, "0", 1),
                                        (.readOnly, "60", 1), (.readOnly, "-1", 1)] {
            let source = session(status: 429, headers: ["Retry-After": value])
            defer { source.invalidateAndCancel() }
            let result = try await HTTPTransport().send(request, using: source, replay: policy, maximumResponseBytes: 16)
            #expect(result.http.statusCode == 429)
            #expect(NetworkProtocol.state.count == count)
        }
    }

    @Test func cancellingServerBackoffDoesNotIssueAnotherRequest() async throws {
        let source = session(status: 503, headers: ["Retry-After": "5"])
        defer { source.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://example.invalid/query")!)
        let task = Task {
            try await HTTPTransport().send(request, using: source, replay: .readOnly)
        }
        for _ in 0..<100 where NetworkProtocol.state.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(NetworkProtocol.state.count == 1)
    }

    @Test func ordinaryTransportReportsRetryAndRedactsHeaders() async throws {
        let events = TestLocked<[WUSTDiagnosticEvent]>([])
        let id = UUID()
        let source = session(failures: 1, headers: ["Content-Type": "text/html; secret=sentinel"])
        let request = URLRequest(url: URL(string: "https://example.invalid/query?secret=sentinel")!)
        _ = try await WUSTOperation.weLearnTasks.perform(diagnosticID: id, diagnostics: { event in
            events.withLock { $0.append(event) }
        }) {
            try await HTTPTransport().send(request, using: source, replay: .readOnly)
        }
        let log = events.withLock { $0 }
        #expect(log.count == 2)
        #expect(log.allSatisfy { $0.id == id && $0.retryCount == 1 })
        #expect(log.last?.status == 200)
        #expect(log.last?.declared == .html)
        #expect(!String(reflecting: log).contains("sentinel"))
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
        #expect(throws: HTTPError.unexpectedRedirect(final)) {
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

    @Test func passwordLoginRejectsOversizedForm() async {
        let session = session(headers: ["Content-Length": "12000001"])
        defer { session.invalidateAndCancel() }
        await #expect(throws: AuthServerLoginError.responseFailure(.responseTooLarge)) {
            try await AuthServerLoginService().prepare(
                using: session, prepareAutomaticCaptcha: false, diagnostics: nil
            )
        }
        #expect(NetworkProtocol.state.count == 1)
    }

    @Test func personalServicesCapTheirFirstResponseAndKeepAuthenticationErrors() async {
        let headers = ["Content-Length": "12582913"]
        let oversized = session(headers: headers)
        defer { oversized.invalidateAndCancel() }
        await #expect {
            try await StudentAvatarService().fetchAvatar(using: oversized)
        } throws: { ($0 as? WUSTFailure)?.code == .tooLarge }
        await #expect {
            try await PersonalCenterService().fetchNickname(using: oversized)
        } throws: { ($0 as? WUSTFailure)?.code == .tooLarge }
        #expect(NetworkProtocol.state.count == 2)

        let expired = session(status: 401, headers: headers)
        defer { expired.invalidateAndCancel() }
        await #expect {
            try await StudentAvatarService().fetchAvatar(using: expired)
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        await #expect {
            try await PersonalCenterService().fetchNickname(using: expired)
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        #expect(NetworkProtocol.state.count == 2)
    }

    @Test func rejectReturnsOriginalRedirectWithoutMarkingAFailure() throws {
        let first = URL(string: "https://example.invalid/start")!
        let next = URL(string: "https://example.invalid/final")!
        let session = session()
        defer { session.invalidateAndCancel() }

        let task = session.dataTask(with: first)
        let response = HTTPURLResponse(url: first, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": next.absoluteString])!
        let gate = HTTPRedirectGate(policy: .reject)
        gate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: next)) {
            #expect($0 == nil)
        }
        try gate.checkRefused()
        #expect(NetworkProtocol.state.count == 0)
    }

    @Test func teachingRedirectsDistinguishLoginGatewayAndUnknownDestinations() async throws {
        let source = URL(string: "https://bkjx.wust.edu.cn/jsxsd/example")!
        let request = URLRequest(url: source)
        let destinations: [(String, any Error)] = [
            ("https://auth.wust.edu.cn/authserver/login", TeachingPageLoader.Failure.authenticationRequired),
            ("https://auth.wust.edu.cn/lyuapServer/login", TeachingPageLoader.Failure.authenticationRequired),
            ("https://atrust.wust.edu.cn/controller/v1/public/verify", AuthServerLoginError.gatewayVerificationRequired),
            ("https://auth.wust.edu.cn:8000/authserver/login", HTTPError.unexpectedRedirect(URL(string: "https://auth.wust.edu.cn:8000/authserver/login"))),
            ("https://example.invalid/", HTTPError.unexpectedRedirect(URL(string: "https://example.invalid/")))
        ]
        for (address, expected) in destinations {
            let session = session(redirect: URL(string: address))
            defer { session.invalidateAndCancel() }
            do {
                _ = try await TeachingPageLoader().fetch(request, using: session)
                Issue.record("Expected the redirect to be rejected")
            } catch {
                switch expected {
                case let expected as HTTPError: #expect((error as? HTTPError) == expected)
                case is AuthServerLoginError: #expect((error as? AuthServerLoginError) == .gatewayVerificationRequired)
                default: #expect(error is TeachingPageLoader.Failure)
                }
            }
            #expect(NetworkProtocol.state.count == 1)
        }

    }

    @Test func noticePDFMapsTheStreamingLimit() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let document = NoticeDocument(url: URL(string: "https://www.wust.edu.cn/file.pdf")!,
                                      sourceURL: URL(string: "https://www.wust.edu.cn/info/1000/1000.htm")!)
        await #expect {
            try await NoticeService(maximumPDFBytes: 2).fetchPDF(document, using: session)
        } throws: { ($0 as? WUSTFailure)?.code == .tooLarge }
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
            let url = result.redirect ?? request.url!
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: result.status, httpVersion: nil, headerFields: result.headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("body".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var failures = 0
        private var status = 200
        private var requests = 0
        private var redirect: URL?
        private var headers: [String: String]?
        var count: Int { lock.withLock { requests } }

        func reset(failures: Int, status: Int, redirect: URL?, headers: [String: String]?) {
            lock.withLock {
                self.failures = failures
                self.status = status
                self.redirect = redirect
                self.headers = headers
                requests = 0
            }
        }

        func next() -> (fail: Bool, status: Int, redirect: URL?, headers: [String: String]?) {
            lock.withLock {
                requests += 1
                return (requests <= failures, status, requests == 1 ? redirect : nil, headers)
            }
        }
    }
}

private final class StalledBodyProtocol: URLProtocol, @unchecked Sendable {
    static let events = TestLocked((started: false, stopped: false))
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([1]))
        Self.events.withLock { $0.started = true }
        // Deliberately leave the body open until the caller cancels.
    }
    override func stopLoading() { Self.events.withLock { $0.stopped = true } }
}

@Test func cancellationStopsStalledResponseBody() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StalledBodyProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let request = URLRequest(url: URL(string: "https://example.invalid/stall")!, timeoutInterval: 3)
    let task = Task {
        try await WUSTOperation.weLearnTasks.perform {
            try await HTTPTransport().send(request, using: session)
        }
    }
    defer { task.cancel() }
    for _ in 0..<100 where !StalledBodyProtocol.events.withLock({ $0.started }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(StalledBodyProtocol.events.withLock { $0.started })
    task.cancel()
    for _ in 0..<100 where !StalledBodyProtocol.events.withLock({ $0.stopped }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(StalledBodyProtocol.events.withLock { $0.stopped })
    await #expect(throws: CancellationError.self) { try await task.value }
}

extension HTTPTransportTests {
    @Test func declaredTeachingAndNoticeEncodings() throws {
        let url = try #require(URL(string: "https://example.invalid/"))
        func decode(_ charset: String, _ data: Data) throws -> String {
            let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=\(charset)"]))
            return try HTTPResponse(data: data, http: http, url: url).htmlText()
        }
        let legacy = Data([0xd6, 0xd0, 0xce, 0xc4])
        for charset in ["GBK", "gb2312", "GB18030"] {
            #expect(try decode(charset, legacy) == "中文")
            #expect(try decode(charset, Data("中文".utf8)) == "中文")
        }
        #expect(throws: HTTPError.self) { try decode("utf-8", legacy) }
    }
}

extension HTTPTransportTests {
    @Test func businessPagesDistinguishStatusFromContent() throws {
        let url = try #require(URL(string: "https://example.invalid/"))
        let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "text/html; charset=GBK"]))
        func business(_ data: Data) throws -> String {
            try HTTPResponse(data: data, http: http, url: url).businessHTMLText()
        }
        for html in CompatibilitySamples.ordinaryBusinessPages {
            let data = Data(html.utf8)
            #expect(try business(data) == html)
            #expect(throws: WUSTFailureReason.unexpectedContent) { try ParsingDiagnostics.validate(data, expecting: .json) }
        }
        for encoding in [String.Encoding.utf8, HTTPResponse.legacyChinese] {
            let data = try #require(CompatibilitySamples.delayedMaintenance.data(using: encoding))
            #expect(throws: WUSTFailureReason.maintenance) { try business(data) }
            #expect(throws: WUSTFailureReason.maintenance) { try ParsingDiagnostics.validate(data, expecting: .json) }
        }
        for form in ["<form id='loginFromId'></form>", "<FORM id=qrLoginForm></FORM>",
                     "<form action='/authserver/login'><input type=password></form>"] {
            let data = Data(form.utf8)
            #expect(throws: WUSTFailureReason.loginPage) { try business(data) }
            #expect(throws: WUSTFailureReason.loginPage) { try ParsingDiagnostics.validate(data, expecting: .json) }
            try ParsingDiagnostics.validate(data, expecting: .html)
        }
        #expect(throws: WUSTFailureReason.unexpectedContent) { try business(Data("{}".utf8)) }
        #expect(throws: WUSTFailureReason.empty) { try business(Data()) }
    }
}

extension HTTPTransportTests {
    @Test func serviceLandingRequiresExplicitSchoolLoginEvidence() throws {
        func landing(_ path: String, _ body: String, status: Int = 200) throws -> Bool {
            let url = try #require(URL(string: "https://" + path))
            let http = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return try HTTPResponse(data: Data(body.utf8), http: http, url: url).landedOnSchoolLogin()
        }
        let login = "auth.wust.edu.cn/authserver/login"
        let form = "<form id='pwdFromId'></form>"
        #expect(try landing(login, form))
        #expect(try !landing("bkjx.wust.edu.cn/example", form))
        #expect(throws: WUSTFailureReason.maintenance) { try landing(login, CompatibilitySamples.delayedMaintenance) }
        #expect(throws: WUSTFailureReason.unexpectedContent) { try landing(login, "<html></html>") }
        #expect(throws: WUSTFailureReason.http(503)) { try landing(login, form, status: 503) }
        #expect(throws: WUSTFailureReason.redirect) { try landing("auth.wust.edu.cn/unrelated", form) }
        #expect(throws: WUSTFailureReason.gateway) { try landing("atrust.wust.edu.cn/controller/v1/public/verify", "") }
    }
}
