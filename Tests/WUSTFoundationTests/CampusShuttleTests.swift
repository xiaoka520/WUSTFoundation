import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct CampusShuttleTests {
    @Test(arguments: [CampusShuttlePortal.primary, .backup])
    func callbackNavigationUpgradesToHTTPSBeforeEitherDelegateFollows(_ portal: CampusShuttlePortal) throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let destination = "http://\(portal.rawValue)/#/xcxq?tokenId=synthetic%2Btoken"
        let response = try #require(HTTPURLResponse(
            url: portal.baseURL.appendingPathComponent("shiro-cas"), statusCode: 302,
            httpVersion: nil, headerFields: ["Location": destination]
        ))
        let request = URLRequest(url: URL(string: destination)!)
        let task = session.dataTask(with: portal.baseURL)
        let expected = URL(string: destination.replacingOccurrences(of: "http:", with: "https:"))!
        let auth = AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: response.url)
        auth.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
            #expect($0?.url == expected)
            #expect($0?.httpMethod == "GET")
        }
        let portalDelegate = PortalSSORedirectDelegate(portal: portal)
        portalDelegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
            #expect($0?.url == expected)
        }
        let landing = try #require(portalDelegate.landingURL)
        #expect(landing.scheme == "https")
        #expect(PortalLanding(url: landing, portal: portal).tokenID == "synthetic+token")
    }

    @Test func callbackUpgradeIsRestrictedToTheKnownReadOnlyHomeNavigation() throws {
        let source = URL(string: "https://portal.wust.edu.cn/shiro-cas")!
        let policy = AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn")
        let response = try #require(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        for destination in ["http://other.invalid/", "http://portaltest.wust.edu.cn/", "http://portal.wust.edu.cn:8080/", "http://user:pass@portal.wust.edu.cn/", "http://portal.wust.edu.cn/api/private", "http://auth.wust.edu.cn/authserver/login"] {
            let request = URLRequest(url: URL(string: destination)!)
            #expect(CampusShuttlePortal.secureCallbackRequest(request, from: response) == nil)
            #expect(!policy.permits(request))
        }
        var request = URLRequest(url: URL(string: "http://portal.wust.edu.cn/")!)
        request.httpMethod = "POST"
        request.httpBody = Data("sensitive".utf8)
        #expect(CampusShuttlePortal.secureCallbackRequest(request, from: response) == nil)
        request.httpMethod = "GET"
        #expect(CampusShuttlePortal.secureCallbackRequest(request, from: response) == nil)
        request.httpBody = nil
        for address in ["https://portal.wust.edu.cn/auth", "http://portal.wust.edu.cn/shiro-cas", "https://other.invalid/shiro-cas"] {
            let other = try #require(HTTPURLResponse(url: URL(string: address)!, statusCode: 302, httpVersion: nil, headerFields: nil))
            #expect(CampusShuttlePortal.secureCallbackRequest(request, from: other) == nil)
        }
    }

    @Test func adoptingSchoolCookiesKeepsPortalCookiesScopedToTheirHost() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let portal = try #require(HTTPCookie(properties: [
            .name: "tokenId", .value: "synthetic-portal", .domain: "portal.wust.edu.cn",
            .path: "/", .secure: "TRUE"
        ]))
        let unrelated = try #require(HTTPCookie(properties: [
            .name: "unrelated", .value: "synthetic", .domain: "example.com", .path: "/"
        ]))
        let library = try #require(HTTPCookie(properties: [
            .name: "library", .value: "synthetic", .domain: "libsys.wust.edu.cn", .path: "/", .secure: "TRUE"
        ]))
        try UndergraduateAuthService().importSessionCookies([portal, library, unrelated], into: session, diagnostics: nil)
        #expect(session.configuration.httpCookieStorage?.cookies(for: LibraryAuthentication.serviceURL)?.contains { $0.name == "library" } == true)
        let storage = try #require(session.configuration.httpCookieStorage)
        #expect(storage.cookies(for: CampusShuttle.scheduleURL)?.contains { $0.name == "tokenId" } == true)
        #expect(storage.cookies(for: CampusShuttle.backupScheduleURL)?.contains { $0.name == "tokenId" } != true)
        #expect(storage.cookies?.contains { $0.domain == "example.com" } != true)
    }

    @Test func clientRenewsCredentialsThenRetriesPortalQuery() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShuttleProtocol.self]
        let client = try WUSTLoginClient(username: "synthetic-account", sessionConfiguration: configuration)
        let renewed = try WUSTLoginClient(username: "synthetic-account", sessionConfiguration: configuration)
        ShuttleProtocol.state.reset(primary: .authenticationRequired, backup: .authenticationRequired, storage: nil)

        let schedule = try await client.fetchCampusShuttleSchedule(renewSession: {
            try await renewed.withSiteSession { session in
                ShuttleProtocol.state.reset(primary: .available, backup: .unavailable,
                                            storage: session.configuration.httpCookieStorage)
            }
            return renewed
        })

        #expect(schedule.departures.map(\.departureTime) == ["08:00"])
        #expect(ShuttleProtocol.state.visitedPortals() == [.primary])
    }

    @Test func primarySuccessDoesNotContactBackup() async throws {
        let session = makeSession(primary: .available, backup: .unavailable)
        defer { session.invalidateAndCancel() }

        let schedule = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(schedule.departures.map(\.departureTime) == ["08:00"])
        #expect(ShuttleProtocol.state.visitedPortals() == [.primary])
        _ = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(ShuttleProtocol.state.ssoCount(for: .primary) == 1)
    }

    @Test(arguments: [ShuttleProtocol.Outcome.authenticationRequired, .unavailable, .invalidResponse, .invalidSchedule])
    fileprivate func primaryFailureUsesBackup(_ primary: ShuttleProtocol.Outcome) async throws {
        let session = makeSession(primary: primary, backup: .available)
        defer { session.invalidateAndCancel() }

        let schedule = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(schedule.departures.map(\.departureTime) == ["09:00"])
        #expect(ShuttleProtocol.state.visitedPortals() == [.primary, .backup])
        #expect(ShuttleProtocol.state.ssoCount(for: .primary) <= 1)
        #expect(ShuttleProtocol.state.ssoCount(for: .backup) == 1)
    }

    @Test func originalPortalCanUseCASCookieWithoutAccessToken() async throws {
        let session = makeSession(primary: .cookieOnly, backup: .unavailable)
        defer { session.invalidateAndCancel() }
        let schedule = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(schedule.departures.map(\.departureTime) == ["08:00"])
        #expect(ShuttleProtocol.state.visitedPortals() == [.primary])
    }

    @Test func backupCanUseItsOwnCookieWhenProfileHasNoToken() async throws {
        let session = makeSession(primary: .unavailable, backup: .cookieOnly)
        defer { session.invalidateAndCancel() }
        let schedule = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(schedule.departures.map(\.departureTime) == ["09:00"])
    }

    @Test func callbackCredentialsTakePrecedenceWhenNewPortalUsesRedirect() async throws {
        let session = makeSession(primary: .unavailable, backup: .redirectToken)
        defer { session.invalidateAndCancel() }

        let schedule = try await CampusShuttleService().fetchSchedule(using: session)
        #expect(schedule.departures.map(\.departureTime) == ["09:00"])
    }

    @Test func callbackCredentialsAreScopedToTheSelectedPortal() {
        let url = URL(string: "https://portaltest.wust.edu.cn/#/xcxq?tokenId=synthetic%2Btoken&Authorization=bad%0Avalue")!
        #expect(PortalLanding(url: url, portal: .backup).tokenID == "synthetic+token")
        #expect(PortalLanding(url: url, portal: .backup).authorization == nil)
        #expect(PortalLanding(url: url, portal: .primary).tokenID == nil)
    }

    @Test func redirectDelegatePreservesFragmentFromLocation() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let portal = CampusShuttlePortal.backup
        let request = URLRequest(url: portal.baseURL)
        let task = session.dataTask(with: request)
        let response = try #require(HTTPURLResponse(
            url: portal.baseURL.appendingPathComponent("shiro-cas"), statusCode: 302,
            httpVersion: nil, headerFields: ["Location": "/#/xcxq?tokenId=synthetic"]
        ))
        let delegate = PortalSSORedirectDelegate(portal: portal)

        delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
            #expect($0?.url == portal.baseURL)
        }

        let landing = try #require(delegate.landingURL)
        #expect(PortalLanding(url: landing, portal: portal).tokenID == "synthetic")
    }

    @Test func renderedTableKeepsCaptionAndNotes() throws {
        let html = """
        <table>
          <caption>校车时刻表</caption>
          <tr><th>日期</th><th>起点</th><th>终点</th><th>发车时间</th><th>行 车 线 路</th></tr>
          <tr><td>工作日</td><td>青山</td><td>黄家湖</td><td>06:50</td><td>经临江大道</td></tr>
        </table>
        <p>注：节假日除外。</p>
        """
        let schedule = try CampusShuttle.parseRenderedSchedule(html)
        #expect(schedule.title == "校车时刻表")
        #expect(schedule.departures.map(\.departureTime) == ["06:50"])
        #expect(schedule.notes == ["注：节假日除外。"])
    }

    @Test func bothPortalsRequireAuthenticationAtMostOnceEach() async {
        let session = makeSession(primary: .authenticationRequired, backup: .authenticationRequired)
        defer { session.invalidateAndCancel() }
        await #expect(throws: CampusShuttleError.authenticationRequired) {
            try await CampusShuttleService().fetchSchedule(using: session)
        }
        #expect(ShuttleProtocol.state.ssoCount(for: .primary) == 1)
        #expect(ShuttleProtocol.state.ssoCount(for: .backup) == 1)
    }

    @Test func cancelledRequestDoesNotContactBackup() async {
        let session = makeSession(primary: .cancelled, backup: .available)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await CampusShuttleService().fetchSchedule(using: session)
            Issue.record("Expected a cancelled request")
        } catch {
            #expect((error as? URLError)?.code == .cancelled)
        }
        #expect(ShuttleProtocol.state.visitedPortals() == [.primary])
    }

    @Test(arguments: [CampusShuttlePortal.primary, .backup])
    func redirectPolicyAllowsOnlyTheSelectedPortalAndSchoolSSO(_ portal: CampusShuttlePortal) {
        let policy = PortalSSORedirectDelegate(portal: portal)
        let otherPortal: CampusShuttlePortal = portal == .primary ? .backup : .primary
        #expect(policy.permits(URLRequest(url: portal.scheduleURL)))
        #expect(policy.permits(URLRequest(url: URL(string: "https://auth.wust.edu.cn/authserver/login")!)))
        #expect(!policy.permits(URLRequest(url: otherPortal.scheduleURL)))
        for url in ["http://\(portal.rawValue)/", "https://foreign.invalid/", "https://secret@\(portal.rawValue)/", "https://\(portal.rawValue):444/"] {
            #expect(!policy.permits(URLRequest(url: URL(string: url)!)))
        }
        var request = URLRequest(url: portal.baseURL)
        request.httpMethod = "POST"
        #expect(!policy.permits(request))
    }

    private func makeSession(primary: ShuttleProtocol.Outcome, backup: ShuttleProtocol.Outcome) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShuttleProtocol.self]
        ShuttleProtocol.state.reset(primary: primary, backup: backup, storage: configuration.httpCookieStorage)
        return URLSession(configuration: configuration)
    }
}

private final class ShuttleProtocol: URLProtocol, @unchecked Sendable {
    enum Outcome: Sendable {
        case available, redirectToken, cookieOnly, authenticationRequired, unavailable, invalidResponse, invalidSchedule, cancelled
    }

    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        switch Self.state.respond(request) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let response):
            let (status, body, url, headers) = response
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: HTTPCookieStorage?
        private var outcomes: [CampusShuttlePortal: Outcome] = [:]
        private var visits: [CampusShuttlePortal] = []
        private var ssoCounts: [CampusShuttlePortal: Int] = [:]

        func reset(primary: Outcome, backup: Outcome, storage: HTTPCookieStorage?) {
            lock.withLock {
                self.storage = storage
                outcomes = [.primary: primary, .backup: backup]
                visits = []
                ssoCounts = [:]
            }
        }

        func visitedPortals() -> [CampusShuttlePortal] { lock.withLock { visits } }
        func ssoCount(for portal: CampusShuttlePortal) -> Int { lock.withLock { ssoCounts[portal, default: 0] } }

        func respond(_ request: URLRequest) -> Result<(Int, String, URL, [String: String]), URLError> {
            lock.lock()
            defer { lock.unlock() }
            let url = request.url!
            guard let portal = url.host.flatMap(CampusShuttlePortal.init(rawValue:)),
                  let outcome = outcomes[portal] else {
                Issue.record("Unexpected shuttle request host")
                return .failure(URLError(.unsupportedURL))
            }
            if visits.last != portal { visits.append(portal) }

            let json = ["Content-Type": "application/json"]
            switch outcome {
            case .unavailable: return .success((503, "{}", url, json))
            case .cancelled: return .failure(URLError(.cancelled))
            default: break
            }

            let cookieToken = "synthetic-\(portal)-cookie"
            if url.path == "/auth" {
                ssoCounts[portal, default: 0] += 1
                let service = portal == .primary ? "https://portal.wust.edu.cn/#/index70" : "https://portaltest.wust.edu.cn/#/xcxq"
                #expect(request.httpMethod == "GET")
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == service)
                if outcome == .authenticationRequired {
                    return .success((200, "<form>login</form>", URL(string: "https://auth.wust.edu.cn/authserver/login")!, ["Content-Type": "text/html"]))
                }
                if outcome == .redirectToken {
                    let landing = URL(string: portal.origin + "/#/xcxq?tokenId=callback-profile&Authorization=callback-card")!
                    return .success((200, "<html>portal</html>", landing, ["Content-Type": "text/html"]))
                }
                storage?.setCookie(HTTPCookie(properties: [.domain: portal.rawValue, .path: "/", .name: "tokenId", .value: cookieToken, .secure: "TRUE"])!)
                return .success((200, "<html>portal</html>", portal.baseURL, ["Content-Type": "text/html"]))
            }

            if url.path == "/tryLoginUserInfo" {
                #expect(request.value(forHTTPHeaderField: "Origin") == portal.origin)
                if ssoCounts[portal, default: 0] == 0 {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                    return .success((302, "{}", url, json))
                }
                #expect(request.value(forHTTPHeaderField: "Authorization") == (outcome == .redirectToken ? "callback-profile" : cookieToken))
                if outcome == .invalidResponse { return .success((200, "not json", url, json)) }
                let profile = outcome == .cookieOnly
                    ? #"{"meta":{"success":true,"statusCode":200},"data":{"userId":"synthetic-user"}}"#
                    : #"{"meta":{"success":true,"statusCode":200},"data":{"userId":"synthetic-user","accessToken":"primary-token","tokenId":"backup-token","departmentId":"test-department"}}"#
                return .success((200, profile, url, json))
            }

            let cardToken: String? = switch outcome {
            case .redirectToken: "callback-card"
            case .cookieOnly: portal == .primary ? nil : cookieToken
            default: portal == .primary ? "primary-token" : "backup-token"
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == cardToken)
            #expect(request.value(forHTTPHeaderField: "loginUserDeptId") == (portal == .primary && outcome != .cookieOnly ? "test-department" : nil))
            let time = portal == .primary ? "08:00" : "09:00"
            let html = outcome == .invalidSchedule ? "<div>changed layout</div>" : "<table><tr><td>日期</td><td>起点</td><td>终点</td><td>发车时间</td><td>行车线路</td></tr><tr><td>工作日</td><td>示例起点</td><td>示例终点</td><td>\(time)</td><td>示例路线</td></tr></table>"
            let data = try! JSONSerialization.data(withJSONObject: ["meta": ["success": true, "statusCode": 200], "data": ["contentDisplay": ["html": html]]])
            return .success((200, String(decoding: data, as: UTF8.self), url, json))
        }
    }
}

extension CampusShuttleTests {
    @Test func portalMetadataPreservesRequiredFieldFailures() throws {
        func parse(_ fields: String) throws -> String? {
            let json = #"{"meta":{\#(fields),"statusCode":"200","extra":{}},"data":"ok","future":[1]}"#
            return try JSONDecoder().decode(PortalResponse<String>.self, from: Data(json.utf8)).data
        }
        #expect(try parse(#""success":"true""#) == "ok")
        #expect(try parse(#""success":1"#) == "ok")
        #expect(try parse(#""success":"0""#) == nil)
        do { _ = try parse(#""other":0"#); Issue.record("Missing success accepted") }
        catch DecodingError.keyNotFound(let key, _) { #expect(key.stringValue == "success") }
        do { _ = try parse(#""success":null"#); Issue.record("Null success accepted") }
        catch DecodingError.valueNotFound(_, let context) { #expect(context.codingPath.map(\.stringValue) == ["meta", "success"]) }
        for field in [#""success":2"#, #""success":"""#, #""success":[]"#] {
            #expect(throws: DecodingError.self) { try parse(field) }
        }
    }
}

extension CampusShuttleTests {
    @Test func mapsShuttleHeadersAndRejectsAmbiguity() throws {
        let html = """
        <table><tr><td>无关</td></tr></table>
        <table><tr><th>始发站</th><th>行车路线</th><th>日期</th><th>终点站</th><th>备注</th><th>发车&nbsp;时间</th></tr>
        <tr><td rowspan=2>A</td><td>R</td><td>周一</td><td>B</td><td></td><td>07：00</td></tr>
        <tr><td>S</td><td>周二</td><td>C</td><td></td><td>08:00</td></tr></table>
        """
        let service = CampusShuttleParser()
        #expect(try service.parse(html).departures.map(\.origin) == ["A","A"])
        for bad in [html + html, html.replacingOccurrences(of: "备注", with: "起点"),
                    html.replacingOccurrences(of: "08:00", with: "")] {
            #expect(throws: CampusShuttleError.self) { try service.parse(bad) }
        }
    }
}
