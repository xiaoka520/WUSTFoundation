import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct WUSTLoginClientTests {
    init() { LoginTestServer.shared.reset() }

    @Test func expiredCreditProbeExchangesOneTicketWithoutSubmittingCredentials() async throws {
        let server = LoginTestServer.shared
        let client = try testClient()
        let cas = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), cas])
        server.update {
            $0.blankPageBody = "<script languge='javascript'>window.location.href='https://auth.wust.edu.cn/lyuapServer/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2Fframework%2FblankPage.jsp'</script>"
            $0.blankPageAfterTicket = ""
            $0.teachingCASStatus = 200
        }
        let report = try await client.fetchCreditProgress()
        #expect(!report.courseCategories.isEmpty)
        #expect(server.count("/authserver/login") == 1)
        #expect(server.count("/lyuapServer/login") == 0)
        #expect(server.count("/jsxsd/xxwcqk/xxwcqk_idxOnzh.do") == 1)
        #expect(!server.requests().contains { $0.httpMethod == "POST" })
    }

    @Test func creditsReuseOnlyFreshValidation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config, reuseTeachingReads: true)
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let server = LoginTestServer.shared
        server.update { $0.blankPageBody = "<p>unrecognized probe</p>" }
        let progress = try await client.fetchCreditProgress()
        #expect(!progress.courseCategories.isEmpty)
        #expect(server.count("/jsxsd/framework/blankPage.jsp") == 1)
        #expect(server.count("/jsxsd/xxwcqk/xxwcqk_idxOnzh.do") == 1)
        #expect(server.count("/authserver/login") == 0)
    }

    @Test func creditsDistinguishSessionAndBusinessMismatch() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let server = LoginTestServer.shared
        let path = "/jsxsd/xxwcqk/xxwcqk_idxOnzh.do"
        server.update { $0.blankPageBody = "<p>unrecognized probe</p>" }
        await #expect { try await client.fetchCreditProgress() } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.code == .unexpectedContent && failure.fieldPath == ["sessionPage"]
        }
        #expect(server.count(path) == 0)
        server.update {
            $0.blankPageBody = ""
            $0.creditBody = #"{"message":"private-sentinel"}"#
        }
        await #expect { try await client.fetchCreditProgress() } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.code == .unexpectedContent && failure.operation == .credits &&
                failure.fieldPath == ["creditPage"] && !String(reflecting: failure).contains("private-sentinel")
        }
        #expect(server.count(path) == 1)
        server.update { $0.creditBody = CreditProgressTests.html }
        let progress = try await client.fetchCreditProgress()
        #expect(!progress.courseCategories.isEmpty)
        #expect(server.count(path) == 2)
        #expect(server.count("/authserver/login") == 0)
    }

    @Test func restoredTeachingReadsReuseValidationAndConsumeFormsOnce() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         reuseTeachingReads: true)
        let token = try #require(HTTPCookie(properties: [.domain: "auth.wust.edu.cn", .path: "/",
                                                       .name: "REFERERCE_TOKEN", .value: "test"]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), token])
        _ = try await client.fetchStudentInfo()
        let terms = try await client.fetchAcademicTerms()
        let term = try #require(terms.terms.first)
        _ = try await client.fetchExamQueryOptions()
        let cached = try #require(await client.verifiedReads)
        #expect(!cached.isFresh(at: cached.verifiedAt.addingTimeInterval(3600)))
        #expect(!cached.isFresh(at: cached.verifiedAt.addingTimeInterval(-60)))
        #expect(await client.verifiedReads?.timetable != nil)
        #expect(await client.verifiedReads?.exams != nil)
        // The fixture only implements entry pages. Even a failed query must consume its form.
        _ = try? await client.fetchTimetable(term: term)
        _ = try? await client.fetchExamSchedule(query: ExamQuery(termID: term.id))
        #expect(await client.verifiedReads?.timetable == nil)
        #expect(await client.verifiedReads?.exams == nil)
        let server = LoginTestServer.shared
        #expect(server.count("/jsxsd/framework/blankPage.jsp") == 1)
        #expect(server.count("/jsxsd/grxx/xsxx") == 1)
        #expect(server.count("/jsxsd/xskb/xskb_list.do") == 1)
        #expect(server.count("/jsxsd/xsks/xsksap_query") == 1)
        _ = try await client.fetchStudentAvatar()
        #expect(server.count("/personalInfo/personCenter/index.html") == 0)
        #expect(server.count("/personalInfo/UserData/user/queryUserData") == 1)
        try await client.logout()
        #expect(await client.verifiedReads == nil)
    }

    @Test func refusedIPv4CheckRotatesTransportAndKeepsSession() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let original = try #require(await client.ipv4Tunnel)
        original.stop()
        LoginTestServer.shared.update { $0.refusedConnections = 1 }
        #expect(try await client.ensureSession().isTeachingReady)
        let replacement = try #require(await client.ipv4Tunnel)
        #expect(original !== replacement)
        #expect(LoginTestServer.shared.count("/authserver/login") == 0)
        LoginTestServer.shared.update { $0.refusedConnections = 3 }
        let count = LoginTestServer.shared.requests().count
        await #expect { try await client.ensureSession() } throws: { ($0 as? WUSTFailure)?.reason == .network(.cannotConnectToHost) }
        #expect(LoginTestServer.shared.requests().count == count + 2)
    }

    @Test func siteFailureRepairsOnlyOnceWithoutReplayingCaller() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let original = try #require(await client.ipv4Tunnel)
        let failed = try await client.withSchoolSession { $0 }
        LoginTestServer.shared.update { $0.refusedConnections = 1 }
        let count = LoginTestServer.shared.requests().count
        await #expect {
            try await client.withSchoolSession {
                try await $0.data(from: URL(string: "https://bkjx.wust.edu.cn/jsxsd/framework/blankPage.jsp")!)
            }
        } throws: { ($0 as? WUSTFailure)?.reason == .network(.cannotConnectToHost) }
        #expect(LoginTestServer.shared.requests().count == count + 1)
        let replacement = try #require(await client.ipv4Tunnel)
        #expect(original !== replacement)
        _ = try await client.repairTransport(after: URLError(.cannotConnectToHost), using: failed)
        #expect(await client.ipv4Tunnel === replacement)
        #expect(try await client.ensureSession().isTeachingReady)
    }

    @Test func signInResultsKeepSchoolAndTeachingReadinessSeparate() {
        #expect(WUSTLoginResult.authenticated(cookie: "fixture").isSignedIn)
        #expect(WUSTLoginResult.authenticated(cookie: "fixture").isTeachingReady)
        #expect(WUSTLoginResult.schoolAuthenticated.isSignedIn)
        #expect(!WUSTLoginResult.schoolAuthenticated.isTeachingReady)
        #expect(!WUSTLoginResult.loginRequired.isSignedIn)
        #expect(!WUSTLoginResult.loginRequired.isTeachingReady)
    }

    @Test func schoolOnlySessionSupportsCookieSnapshotAndRegistrationWithoutTeachingProbe() async throws {
        let client = try testClient()
        let schoolCookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        LoginTestServer.shared.update { $0.blankPageStatus = 503 }
        let result = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), schoolCookie])
        #expect(result.isSignedIn && !result.isTeachingReady)
        let checks = LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp")
        let names = try await client.withSchoolSession { session in
            session.configuration.httpCookieStorage?.cookies?.map(\.name) ?? []
        }
        #expect(names.contains("synthetic-sso"))
        let registration = try await client.makePasskeyRegistration()
        await registration.cancel()
        #expect(LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp") == checks)
        #expect(LoginTestServer.shared.count("/authserver/login") == 0)
        try await client.logout()
        await #expect {
            try await client.withSchoolSession { _ in true }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func injectedConfigurationKeepsCredentialsAndCookiesIsolated() async throws {
        let config = URLSessionConfiguration.default
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config, allowsIPv6: true)
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let transport = try await client.withSchoolSession { $0 }
        #expect(transport.configuration.urlCredentialStorage == nil)
        #expect(transport.configuration.httpCookieStorage !== config.httpCookieStorage)
        #expect(config.urlCredentialStorage != nil)
    }

    @Test func signedOutClientCannotUseSchoolServicesOrCreateRegistration() async throws {
        let client = try testClient()
        await #expect {
            try await client.withSchoolSession { _ in true }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        await #expect {
            try await client.makePasskeyRegistration()
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        #expect(LoginTestServer.shared.requests().isEmpty)
    }

    @Test func publicSuffixCookieIsNeverApplicableToStudentInfo() async throws {
        let recorder = SessionDiagnosticRecorder()
        let cookie = try #require(HTTPCookie(properties: [
            .domain: ".edu.cn", .path: "/", .name: "synthetic", .value: "not-a-valid-school-cookie"
        ]))
        LoginSessionDiagnostic.record(.receivedCookies, cookies: [cookie], diagnostics: { recorder.record($0) })
        let received = try #require(recorder.snapshot().last)
        #expect(received.studentInfoCookieCount == 0)
        #expect(received.storedCookieScopes.first?.domainPermittedForStudentInfo == false)
        #expect(received.storedCookieScopes.first?.appliesToStudentInfo == false)
        #expect(!LoginSessionDiagnostic.isUndergraduateDomain(cookie))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let response = try #require(HTTPURLResponse(url: URL(string: "https://auth.wust.edu.cn/authserver/login")!,
            statusCode: 302, httpVersion: nil,
            headerFields: ["Set-Cookie": "synthetic=value; Domain=.edu.cn; Path=/"]))
        LoginSessionDiagnostic.record(.authenticationRedirect, using: session, response: response,
                                      diagnostics: { recorder.record($0) })
        let event = try #require(recorder.snapshot().last)
        #expect(event.responseCookieScopes.count == 1)
        #expect(event.responseCookieScopes.first?.domainPermittedForStudentInfo == false)
        #expect(event.responseCookieScopes.first?.appliesToStudentInfo == false)
        #expect(event.studentInfoCookieCount == 0)
        let script = Data(#"<script>window.location.href='https://auth.wust.edu.cn/lyuapServer/login?service=private';</script>"#.utf8)
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: script,
                                      diagnostics: { recorder.record($0) })
        let page = try #require(recorder.snapshot().last)
        #expect(page.scriptNavigationHost == "auth.wust.edu.cn")
        #expect(page.scriptNavigationPath == "/lyuapServer/login")
        #expect(page.containsScriptNavigation == true)
        #expect(!String(reflecting: page).contains("private"))
    }


    @Test func universityParentCookieCanEstablishUndergraduateSession() async throws {
        let cookie = try #require(HTTPCookie(properties: [
            .domain: ".wust.edu.cn", .path: "/", .name: "JSESSIONID", .value: "synthetic-parent", .secure: "TRUE"
        ]))
        let client = try testClient()
        #expect(isAuthenticated(try await client.adoptUndergraduateWebSession([cookie])))
        #expect(isAuthenticated(try await client.ensureSession()))
    }

    @Test func responseCookieScopesDistinguishIssuanceFromStorageWithoutValues() throws {
        let recorder = SessionDiagnosticRecorder()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let response = try #require(HTTPURLResponse(
            url: URL(string: "https://bkjx.wust.edu.cn/jsxsd/?ticket=synthetic-secret")!,
            statusCode: 302, httpVersion: nil,
            headerFields: ["Set-Cookie": "JSESSIONID=synthetic-cookie; Domain=bkjx.wust.edu.cn; Path=/jsxsd; Secure"]))
        LoginSessionDiagnostic.record(.authenticationRedirect, using: session, response: response,
            redirectURL: URL(string: "https://bkjx.wust.edu.cn/jsxsd/?ticket=synthetic-next"),
            diagnostics: { recorder.record($0) })
        let event = try #require(recorder.snapshot().last)
        #expect(event.setCookieHeaderPresent)
        #expect(event.responseCookieScopes.count == 1)
        #expect(event.responseCookieScopes.first?.appliesToStudentInfo == true)
        #expect(event.storedCookieScopes.isEmpty)
        #expect(event.studentInfoCookieCount == 0)
        #expect(event.redirectPath == "/jsxsd/")
        #expect(event.cookieAcceptPolicy != nil)
        #expect(event.httpShouldSetCookies == true)
        #expect(!String(reflecting: event).contains("synthetic-secret"))
        #expect(!String(reflecting: event).contains("synthetic-cookie"))
    }


    @Test func diagnosticsStripPathParametersFromAllNavigationSources() throws {
        let recorder = SessionDiagnosticRecorder()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let cookie = try #require(HTTPCookie(properties: [
            .domain: "bkjx.wust.edu.cn", .path: "/jsxsd/%3Bprivate", .name: "fixture", .value: "private"
        ]))
        session.configuration.httpCookieStorage?.setCookie(cookie)
        let url = try #require(URL(string: "https://bkjx.wust.edu.cn/jsxsd/;jsessionid=private"))
        let redirect = try #require(URL(string: "https://auth.wust.edu.cn/authserver/login%3Bprivate"))
        let script = Data(#"<script>location.replace('https://auth.wust.edu.cn/lyuapServer/login;jsessionid=private');</script>"#.utf8)
        LoginSessionDiagnostic.record(.authenticationRedirect, using: session, url: url, redirectURL: redirect,
                                      body: script, diagnostics: { recorder.record($0) })
        let event = try #require(recorder.snapshot().last)
        #expect(event.path == "/jsxsd/")
        #expect(event.redirectPath == "/authserver/login")
        #expect(event.scriptNavigationPath == "/lyuapServer/login")
        #expect(event.storedCookieScopes.first?.path == "/jsxsd/")
        #expect(event.storedCookieScopes.first?.appliesToStudentInfo == false)
        #expect(!String(reflecting: event).contains("private"))
    }

    @Test func sessionDiagnosticsLocateCopyAndValidationWithoutSecrets() async throws {
        let recorder = SessionDiagnosticRecorder()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                        sessionDiagnostics: { recorder.record($0) })
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let events = recorder.snapshot()
        #expect(events.map(\.stage) == [.receivedCookies, .copiedCookies, .cookieReadBeforeValidation,
                                       .sessionCheckRequest, .sessionCheckResponse, .cookieReadAfterValidation,
                                       .studentInfoRequest, .studentInfoResponse])
        #expect(events.allSatisfy { $0.hasStudentInfoCookie })
        #expect(events.filter { $0.statusCode != nil }.map(\.statusCode) == [200, 200])
        #expect(events.last?.host == "bkjx.wust.edu.cn")
        #expect(events.last?.path == "/jsxsd/grxx/xsxx")
        let wrongPathCookie = try #require(HTTPCookie(properties: [
            .domain: "bkjx.wust.edu.cn", .path: "/unrelated/", .name: "JSESSIONID", .value: "synthetic"
        ]))
        await #expect {
            try await client.adoptUndergraduateWebSession([wrongPathCookie])
        } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
        #expect(recorder.snapshot().last?.stage == .cookieReadBeforeValidation)
        #expect(recorder.snapshot().last?.hasStudentInfoCookie == false)
        await #expect {
            try await client.adoptUndergraduateWebSession([])
        } throws: { ($0 as? WUSTFailure)?.code == .incomplete }
        #expect(recorder.snapshot().last?.stage == .cookieReadBeforeValidation)
        #expect(recorder.snapshot().last?.hasStudentInfoCookie == false)
        let response = HTTPURLResponse(url: URL(string: "https://bkjx.wust.edu.cn/jsxsd/?ticket=secret")!,
                                       statusCode: 200, httpVersion: nil, headerFields: nil)!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response,
                                      diagnostics: { recorder.record($0) })
        #expect(recorder.snapshot().last?.path == "/jsxsd/")
        #expect(recorder.snapshot().last?.host == "bkjx.wust.edu.cn")
    }


    @Test func gatewayDuringSessionValidationIsNotAMissingCookie() async throws {
        LoginTestServer.shared.update {
            $0.blankPageBody = "<script>var locationUrl='https://atrust.wust.edu.cn/controller/v1/public/verify?ticket=synthetic';window.location.href=locationUrl;</script>"
        }
        let client = try testClient()
        await #expect {
            try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        } throws: { ($0 as? WUSTFailure)?.code == .gateway }
        #expect(LoginTestServer.shared.count("/jsxsd/grxx/xsxx") == 0)
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.host == "bkjx.wust.edu.cn" })
    }

    @Test func redirectedSessionValidationHasItsOwnFailure() async throws {
        LoginTestServer.shared.update { $0.blankPageRedirect = true }
        let client = try testClient()
        await #expect {
            try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        } throws: { ($0 as? WUSTFailure)?.code == .redirect }
        #expect(LoginTestServer.shared.count("/jsxsd/grxx/xsxx") == 0)
    }

    @Test func schoolCookiesExchangeOnceOverHTTP() async throws {
        let client = try testClient()
        // URLProtocol does not persist redirect cookies. Use a parent-domain
        // cookie and require both the CAS request and the teaching profile read.
        let school = try #require(HTTPCookie(properties: [
            .domain: ".wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        LoginTestServer.shared.update { $0.teachingCASStatus = 200 }
        let result = try await client.exchangeSchoolCookiesForTeachingSession([school])
        #expect(isAuthenticated(result))
        #expect(LoginTestServer.shared.count("/authserver/login") == 1)
        #expect(LoginTestServer.shared.count("/jsxsd/grxx/xsxx") == 1)
    }

    @Test func expiredSchoolCookiesCannotReplaceVerifiedSession() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let school = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        LoginTestServer.shared.update { $0.avatarLoginRequired = true }
        await #expect {
            try await client.exchangeSchoolCookiesForTeachingSession([school])
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        #expect(LoginTestServer.shared.count("/authserver/login") == 1)
        #expect(isAuthenticated(try await client.ensureSession()))
    }

    @Test func teachingCookieAloneCannotStartSchoolExchange() async throws {
        let client = try testClient()
        await #expect {
            try await client.exchangeSchoolCookiesForTeachingSession([testUndergraduateCookie()])
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        #expect(LoginTestServer.shared.count("/authserver/login") == 0)
    }

    @Test func expiredTeachingSessionUsesCASAndClearsInvalidatedState() async throws {
        let client = try testClient()
        let schoolCookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), schoolCookie])
        LoginTestServer.shared.update {
            $0.blankPageRedirect = true
            $0.teachingCASStatus = 200
        }
        #expect(isAuthenticated(try await client.ensureSession()))
        #expect(isAuthenticated(try await client.ensureSession()))
        #expect(LoginTestServer.shared.count("/authserver/login") == 1)
    }

    @Test func ambiguousLoginLandingCannotRevokeCAS() async throws {
        let client = try testClient()
        let school = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), school])
        LoginTestServer.shared.update {
            $0.blankPageRedirect = true
            $0.avatarLoginRequired = true
            $0.loginLandingBody = "<html>系统维护中</html>"
        }
        await #expect { try await client.ensureSession() } throws: { ($0 as? WUSTFailure)?.code == .maintenance }
        LoginTestServer.shared.update {
            $0.avatarLoginRequired = false
            $0.teachingCASStatus = 200
        }
        #expect(try await client.ensureSession().isTeachingReady)
        #expect(!LoginTestServer.shared.requests().contains { $0.httpMethod == "POST" && $0.url?.path == "/authserver/login" })
    }

    @Test func expiredSchoolAndTeachingSessionsRequireLoginAfterOneCASAttempt() async throws {
        let client = try testClient()
        let schoolCookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), schoolCookie])
        LoginTestServer.shared.update {
            $0.blankPageRedirect = true
            $0.avatarLoginRequired = true
        }
        guard case .loginRequired = try await client.ensureSession(),
              case .loginRequired = try await client.ensureSession() else {
            Issue.record("Expected expired school sign-in to require login")
            return
        }
        #expect(LoginTestServer.shared.count("/authserver/login") == 1)
    }

    @Test func unavailableTeachingAndExpiredProfileCannotAuthorizeANewLogin() async throws {
        let client = try testClient()
        let sso = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/authserver", .name: "CASTGC", .value: "fixture", .secure: "TRUE"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), sso], loginUserAgent: "Restored")
        LoginTestServer.shared.update {
            $0.blankPageRedirect = true
            $0.teachingCASStatus = 503
            $0.avatarLoginRequired = true
        }
        await #expect {
            try await client.ensureSession()
        } throws: { ($0 as? WUSTFailure)?.reason == .http(503) }
        #expect(await client.schoolLoginUserAgent == "Restored")
        LoginTestServer.shared.update { $0.teachingCASStatus = 200 }
        let result = try await client.run(kind: .credential) {
            Issue.record("The existing ticket-granting session must be checked first")
            return .loginRequired
        }
        #expect(result.isTeachingReady)
        #expect(LoginTestServer.shared.count("/authserver/login") == 2)
    }

    @Test func expiredTeachingWithoutAnySchoolCookieAllowsExplicitSignIn() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        LoginTestServer.shared.update { $0.blankPageRedirect = true }
        guard case .loginRequired = try await client.ensureSession() else {
            Issue.record("Expected the only session to have expired")
            return
        }
        try await confirmation("a later explicit login may proceed") { started in
            _ = try await client.run(kind: .credential) {
                started()
                return .schoolAuthenticated
            }
        }
    }

    @Test func invalidatedTeachingSessionKeepsSchoolSignInDuringCASOutage() async throws {
        let client = try testClient()
        let schoolCookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), schoolCookie])
        await #expect {
            try await client.withUndergraduateSession(authenticationFailure: { $0 is TimetableError }) { _, _ -> String in
                throw TimetableError.authenticationRequired
            }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        LoginTestServer.shared.update { $0.teachingCASStatus = 503 }
        guard case .schoolAuthenticated = try await client.ensureSession() else {
            Issue.record("Expected school sign-in to survive the teaching CAS outage")
            return
        }
        #expect(LoginTestServer.shared.count("/authserver/login") == 1)
    }

    @Test func teachingMaintenanceKeepsSchoolSessionAndRecoversWithoutNewLogin() async throws {
        let client = try testClient()
        let schoolCookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        LoginTestServer.shared.update { $0.blankPageStatus = 503 }

        guard case .schoolAuthenticated = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), schoolCookie]) else {
            Issue.record("School session was not retained during teaching maintenance")
            return
        }
        #expect(try await client.fetchStudentNickname() == "测试昵称")
        await #expect {
            try await client.fetchAcademicTerms()
        } throws: { ($0 as? WUSTFailure)?.code == .teachingUnavailable }

        LoginTestServer.shared.update { $0.blankPageStatus = 200 }
        #expect(isAuthenticated(try await client.ensureSession()))
        #expect(LoginTestServer.shared.count("/authserver/login") == 0)
    }

    @Test func teachingLandingOutageIsClassifiedSeparatelyFromSchoolAuthFailure() async throws {
        let session = URLSession(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [LoginTestURLProtocol.self]
            return configuration
        }())
        defer { session.invalidateAndCancel() }
        let service = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
        let teachingOutage = try #require(HTTPURLResponse(url: service, statusCode: 503, httpVersion: nil, headerFields: nil))
        let authURL = URL(string: "https://auth.wust.edu.cn/authserver/login")!
        let authOutage = try #require(HTTPURLResponse(url: authURL, statusCode: 503, httpVersion: nil, headerFields: nil))
        #expect(try await AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: Data(), response: teachingOutage, service: service, using: session
        ))
        #expect(try await !AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: Data(), response: authOutage, service: service, using: session
        ))

        LoginTestServer.shared.update { $0.avatarLoginRequired = true }
        #expect(try await !AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: Data(), response: teachingOutage, service: service, using: session
        ))
    }

    @Test func teachingFailureDoesNotProveSchoolSignIn() async throws {
        let client = try testClient()
        let schoolCookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        LoginTestServer.shared.update {
            $0.blankPageStatus = 503
            $0.avatarLoginRequired = true
        }
        await #expect {
            try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), schoolCookie])
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        guard case .loginRequired = try await client.ensureSession() else {
            Issue.record("An unverified school session was retained")
            return
        }
    }

    @Test func academicTermsUseRealStudentIDWhenLoginUsesPhone() async throws {
        LoginTestServer.shared.update { $0.studentID = "202600000001" }
        let client = try testClient(username: "13800000000")
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let terms = try await client.fetchAcademicTerms()
        #expect(terms.terms.map(\.id) == ["2027-2028-1", "2026-2027-2", "2026-2027-1"])
        #expect(terms.selectedTermID == "2026-2027-1")
        let exams = try await client.fetchExamQueryOptions()
        let grades = try await client.fetchGradeQueryOptions()
        #expect(exams.terms.map(\.id) == terms.terms.map(\.id))
        #expect(exams.selectedTermID == terms.selectedTermID)
        #expect(grades.terms.map(\.id) == [""] + terms.terms.map(\.id))
        LoginTestServer.shared.update { $0.selectedTermID = "2025-2026-1" }
        #expect(try await client.fetchAcademicTerms().selectedTermID == nil)
        #expect(try await client.fetchExamQueryOptions().selectedTermID == nil)
    }

    @Test func academicTermsCanAllPrecedeAdmission() async throws {
        LoginTestServer.shared.update { $0.studentID = "202800000001" }
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let terms = try await client.fetchAcademicTerms()
        #expect(terms.terms.isEmpty)
        #expect(terms.selectedTermID == nil)
    }

    @Test func academicTermsPreserveUnknownIDsAndMissingAdmissionYear() async throws {
        LoginTestServer.shared.update { $0.academicTermIDs = ["2025-2026-1", "custom-term"] }
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        #expect(try await client.fetchAcademicTerms().terms.map(\.id) == ["2025-2026-1", "custom-term"])
        LoginTestServer.shared.update { $0.studentID = "202600000001" }
        #expect(try await client.fetchAcademicTerms().terms.map(\.id) == ["custom-term"])
    }

    @Test func serviceTicketUsesLoginAgentAndCoalescesReads() async throws {
        let client = try testClient()
        let source = URLSession(configuration: .ephemeral)
        defer { source.invalidateAndCancel() }
        let jar = try #require(source.configuration.httpCookieStorage)
        jar.setCookie(try testUndergraduateCookie())
        jar.setCookie(try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/authserver", .name: "CASTGC", .value: "fixture", .secure: "TRUE"
        ])))
        _ = try await client.completeSchoolLogin(using: source, loginUserAgent: "TestLoginAgent")
        let server = LoginTestServer.shared
        server.update { $0.serviceLanding = SchoolLoginDestination.secondClass.serviceURL; $0.delay = 0.02 }
        async let a = client.prepareSchoolService(.secondClass)
        async let b = client.prepareSchoolService(.secondClass)
        let results = try await [a, b]
        #expect(results == [true, true])
        #expect(try await client.prepareSchoolService(.secondClass))
        let requests = server.requests().filter { $0.url?.path == "/authserver/login" }
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "TestLoginAgent")
        #expect(request.url?.query?.contains("xg.wust.edu.cn") == true)
        server.update { $0.serviceLanding = nil }
        #expect(try await !client.prepareSchoolService(.library))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        #expect(try await !client.prepareSchoolService(.secondClass))
        #expect(server.count("/authserver/login") == 2)
    }

    @Test func restoredCookiesKeepLoginAgentAndRefreshOnlyRejectedService() async throws {
        let server = LoginTestServer.shared
        let client = try testClient()
        let cas = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/authserver", .name: "CASTGC", .value: "fixture", .secure: "TRUE"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), cas], loginUserAgent: "SavedAgent")
        #expect(await client.schoolLoginUserAgent == "SavedAgent")
        server.update { $0.serviceLanding = SchoolLoginDestination.library.serviceURL }
        #expect(try await client.prepareSchoolService(.library))
        server.update { $0.serviceLanding = SchoolLoginDestination.campusNotices.serviceURL; $0.delay = 0.02 }
        #expect(try await client.prepareSchoolService(.campusNotices))
        async let a = client.prepareSchoolService(.campusNotices, refreshing: true)
        async let b = client.prepareSchoolService(.campusNotices, refreshing: true)
        let results = try await [a, b]
        #expect(results == [true, true])
        #expect(try await client.prepareSchoolService(.library))
        let requests = server.requests().filter { $0.url?.path == "/authserver/login" }
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "User-Agent") == "SavedAgent" })
        try await client.logout()
        #expect(await client.schoolLoginUserAgent == nil)
        #expect(try await !client.prepareSchoolService(.campusNotices))
    }

    @Test func independentCASCheckDistinguishesLoginFromProfileFailure() async throws {
        let client = try testClient()
        let stale = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/authserver", .name: "CASTGC", .value: "fixture", .secure: "TRUE"
        ]))
        let server = LoginTestServer.shared
        #expect(try await !client.restoreSchoolSSOSession([testUndergraduateCookie()]))
        #expect(server.requests().isEmpty)
        #expect(try await !client.restoreSchoolSSOSession([stale]))
        server.update { $0.serviceLanding = SchoolLoginDestination.personalCenter.serviceURL; $0.personalEntryExpired = true }
        await #expect {
            try await client.restoreSchoolSSOSession([stale])
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        server.update { $0.personalEntryExpired = false; $0.studentID = "different" }
        await #expect {
            try await client.restoreSchoolSSOSession([stale])
        } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        #expect(await client.verifiedSiteStudentID == nil)
        server.update { $0.studentID = "test-account" }
        #expect(try await client.restoreSchoolSSOSession([stale], loginUserAgent: "SavedAgent"))
        #expect(await client.verifiedSiteStudentID == "test-account")
        #expect(await client.schoolLoginUserAgent == "SavedAgent")
        #expect(server.requests().allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func ticketRedirectIsConfinedToTheRequestedService() throws {
        let site = SchoolLoginDestination.library
        let delegate = SchoolServiceTicket(service: site.serviceURL)
        let login = try #require(SchoolServiceTicket.request(for: site, userAgent: "agent")?.url)
        #expect(delegate.permits(URLRequest(url: site.serviceURL), from: login))
        for target in ["http://libsys.wust.edu.cn/meta-local/opac/cas/rosetta",
                       "https://libsys.wust.edu.cn/other", "https://xg.wust.edu.cn/",
                       "https://libsys.wust.edu.cn:8443/meta-local/opac/cas/rosetta"] {
            let url = try #require(URL(string: target))
            #expect(!delegate.permits(URLRequest(url: url), from: login))
        }
        #expect(SchoolServiceTicket.request(for: .teaching, userAgent: "agent") == nil)
        for other in [SchoolLoginDestination.personalCenter, .chaoxing, .campusNotices] {
            let request = try #require(SchoolServiceTicket.request(for: other, userAgent: "agent"))
            let parts = try #require(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            #expect(parts.queryItems == [URLQueryItem(name: "service", value: AuthServerNavigation.serviceIdentifier(for: other.serviceURL))])
            let policy = SchoolServiceTicket(service: other.serviceURL)
            #expect(policy.permits(URLRequest(url: other.serviceURL), from: request.url))
            #expect(!policy.permits(URLRequest(url: site.serviceURL), from: request.url))
        }
    }

    @Test func chaoxingCanUseVerifiedCASWithoutSharingSiteCookies() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         verifySiteLoginWithProfile: true)
        let source = URLSession(configuration: config)
        defer { source.invalidateAndCancel() }
        let ticket = try #require(HTTPCookie(properties: [.domain: "auth.wust.edu.cn", .path: "/authserver",
                                                         .name: "CASTGC", .value: "test", .secure: "TRUE"]))
        source.configuration.httpCookieStorage?.setCookie(ticket)
        _ = try await client.completeSchoolLogin(using: source, destination: .personalCenter)
        let other = try testClient(username: "other-account")
        await #expect {
            try await other.tryChaoxingSSO(from: client)
        } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        let target = try testClient()
        let rejected = try await target.tryChaoxingSSO(from: client) { _ in throw ChaoxingInboxError.loginForm }
        #expect(!rejected)
        let accepted = try await target.tryChaoxingSSO(from: client) { session in
            let jar = try #require(session.configuration.httpCookieStorage)
            #expect(jar.cookies?.contains { $0.name == "CASTGC" } == true)
            let cookie = try #require(HTTPCookie(properties: [.domain: "fysso.chaoxing.com", .path: "/",
                                                             .name: "synthetic", .value: "ok", .secure: "TRUE"]))
            jar.setCookie(cookie)
        }
        #expect(accepted)
        let server = LoginTestServer.shared
        #expect(server.count("/authserver/login") == 0)
        let original = try await client.withSchoolSession { $0.configuration.httpCookieStorage?.cookies ?? [] }
        #expect(!original.contains { $0.domain.hasSuffix(".chaoxing.com") })
    }

    @Test func restoredChaoxingValidatesDirectoryOnceAndRejectsExpiry() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        #expect(try await !client.restoreChaoxingCourses())
        let uid = try #require(HTTPCookie(properties: [.domain: ".chaoxing.com", .path: "/",
                                                      .name: "_uid", .value: "test", .secure: "TRUE"]))
        try await client.withSchoolSession { session in
            session.configuration.httpCookieStorage?.setCookie(uid)
        }
        let server = LoginTestServer.shared
        #expect(try await client.restoreChaoxingCourses())
        _ = try await client.fetchChaoxingCourseTasks()
        #expect(server.count("/mooc2-ans/visit/courselistdata") == 1)
        #expect(server.count("/cassso/whkjdx") == 0)
        server.update { $0.courseDirectoryStatus = 401 }
        #expect(try await !client.restoreChaoxingCourses())
        #expect(server.count("/mooc2-ans/visit/courselistdata") == 2)
    }

    @Test func verifiedLoginAvatarIsConsumedOnceWithoutAnotherDownload() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         verifySiteLoginWithProfile: true)
        let source = URLSession(configuration: config)
        defer { source.invalidateAndCancel() }
        let server = LoginTestServer.shared
        let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
        server.update { $0.profileImage = image }
        _ = try await client.completeSchoolLogin(using: source, destination: .personalCenter)
        #expect(try await client.fetchStudentAvatar() == Data(base64Encoded: image))
        #expect(server.count("/personalInfo/UserData/user/queryUserData") == 0)
        #expect(try await client.fetchStudentAvatar() == nil)
        #expect(server.count("/personalInfo/UserData/user/queryUserData") == 1)
    }

    @Test func missingOrInvalidProfileImageFallsBackAndLogoutDropsPendingAvatar() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         verifySiteLoginWithProfile: true)
        let source = URLSession(configuration: config)
        defer { source.invalidateAndCancel() }
        let server = LoginTestServer.shared
        for image in ["", "invalid!"] {
            server.update { $0.profileImage = image }
            _ = try await client.completeSchoolLogin(using: source, destination: .personalCenter)
            #expect(try await client.fetchStudentAvatar() == nil)
        }
        #expect(server.count("/personalInfo/UserData/user/queryUserData") == 2)
        server.update { $0.profileImage = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=" }
        _ = try await client.completeSchoolLogin(using: source, destination: .personalCenter)
        try await client.logout()
        await #expect { try await client.fetchStudentAvatar() } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func personalRestoreRequiresMatchingProfileAndIsolatesTeachingCookies() async throws {
        let client = try testClient()
        let teaching = try testUndergraduateCookie()
        let personal = try #require(HTTPCookie(properties: [.domain: "auth.wust.edu.cn", .path: "/personalInfo",
                                                            .name: "JSESSIONID", .value: "test", .secure: "TRUE"]))
        let server = LoginTestServer.shared
        #expect(try await !client.restorePersonalCenterSession([teaching]))
        #expect(server.requests().isEmpty)
        server.update { $0.personalEntryExpired = true }
        #expect(try await !client.restorePersonalCenterSession([personal]))
        server.update { $0.personalEntryExpired = false; $0.studentID = "other" }
        await #expect {
            try await client.restorePersonalCenterSession([personal])
        } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        #expect(await client.verifiedSiteStudentID == nil)
        server.update { $0.studentID = "test-account" }
        #expect(try await client.restorePersonalCenterSession([personal, teaching]))
        #expect(try await client.fetchStudentNickname() == "测试昵称")
        let cookies = try await client.withSchoolSession { $0.configuration.httpCookieStorage?.cookies ?? [] }
        #expect(cookies.contains { $0.domain == "auth.wust.edu.cn" && $0.name == "JSESSIONID" })
        #expect(!cookies.contains { $0.domain == "bkjx.wust.edu.cn" })
        #expect(server.count("/authserver/login") == 0)
        #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 2)
    }

    @Test func siteLoginVerifiesAccountWithoutTeachingOrDuplicateProfile() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         verifySiteLoginWithProfile: true)
        let source = URLSession(configuration: config)
        defer { source.invalidateAndCancel() }
        let result = try await client.completeSchoolLogin(using: source, destination: .personalCenter)
        #expect(result.isSignedIn && !result.isTeachingReady)
        #expect(await client.verifiedSiteStudentID == "test-account")
        _ = try await client.fetchIdentityQRCode()
        #expect(try await client.fetchStudentNickname() == "测试昵称")
        let server = LoginTestServer.shared
        #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 1)
        #expect(!server.requests().contains { $0.url?.host == "bkjx.wust.edu.cn" })
        let other = try testClient()
        #expect(try await !other.tryChaoxingSSO(from: client))
        try await client.logout()
        #expect(await client.verifiedSiteStudentID == nil)
        server.update { $0.studentID = "another-account" }
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await client.completeSchoolLogin(using: source, destination: .personalCenter)
        }
        #expect(await client.verifiedSiteStudentID == nil)
    }

    @Test func concurrentNicknameAndCodeShareOnlyProfileRequests() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let server = LoginTestServer.shared
        let before = server.requests().count
        async let nickname = client.fetchStudentNickname()
        async let code = client.fetchIdentityQRCode()
        let (name, qr) = try await (nickname, code)
        #expect(name == "测试昵称")
        #expect(!qr.imageData.isEmpty)
        let requests = server.requests().dropFirst(before)
        #expect(requests.count == 4)
        #expect(requests.filter { $0.httpMethod == "POST" }.count == 1)
        #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 1)
    }

    @Test func personalCenterSharesProfileAcrossCodeAndNicknameOnlyOnce() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let server = LoginTestServer.shared
        let before = server.requests().count
        _ = try await client.fetchIdentityQRCode { _ in
            Issue.record("Unexpected renewal")
            return client
        }
        #expect(try await client.fetchStudentNickname() == "测试昵称")
        #expect(server.requests().count == before + 4)
        #expect(server.count("/personalInfo/personalMobile/index.html") == 1)
        #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 1)
        _ = try await client.fetchStudentNickname()
        #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 2)
    }

    @Test func nicknameAndIdentityCodeUsePersonalCenterWithoutMutatingStudentInfo() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        #expect(try await client.fetchStudentNickname() == "测试昵称")
        let qr = try await client.fetchIdentityQRCode()
        #expect(qr.sceneName == "通行")
        #expect(qr.expiresAt > qr.fetchedAt)
        #expect(qr.expiresAt.timeIntervalSince(qr.fetchedAt) <= 15)
        #expect(!qr.imageData.isEmpty)
        #expect(String(reflecting: qr) == "IdentityQRCode")
        let photo = try #require(LoginTestServer.shared.requests().last)
        #expect(photo.httpMethod == "POST")
        #expect(photo.url?.query == nil)
        LoginTestServer.shared.update { $0.avatarLoginRequired = true }
        await #expect { try await client.fetchStudentNickname() } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func personalRenewalStopsBeforeRepeatingCodeIssuance() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let server = LoginTestServer.shared
        server.update { $0.personalEntryExpired = true; $0.codeIssueExpired = true }
        await #expect {
            try await client.fetchIdentityQRCode { destination in
                #expect(destination == .personalCenter)
                #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 0)
                server.update { $0.personalEntryExpired = false }
                return client
            }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        let entries = server.requests().filter { $0.url?.path == "/personalInfo/personalMobile/index.html" }
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.value(forHTTPHeaderField: "X-Requested-With") == nil })
        #expect(server.count("/authserver/identityQrCode/getExIdentityQrCodePhoto.htl") == 1)
    }

    @Test func avatarUsesRetainedAuthCookiesAndExplicitStudentInfoOption() async throws {
        let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
        LoginTestServer.shared.update {
            $0.avatarJSON = #"{"code":"0","datas":{"headImageIcon":""# + image + #""}}"#
        }
        let token = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "REFERERCE_TOKEN",
            .value: "synthetic-token", .secure: "TRUE"
        ]))
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), token])
        #expect(try await client.fetchStudentInfo().avatarData == nil)
        #expect(LoginTestServer.shared.count("/personalInfo/personCenter/index.html") == 0)
        let info = try await client.fetchStudentInfo(includeAvatar: true)
        #expect(info.avatarData == Data(base64Encoded: image))
        let request = try #require(LoginTestServer.shared.requests().last { $0.url?.path.hasSuffix("/queryUserData") == true })
        #expect(request.value(forHTTPHeaderField: "refererToken") == "synthetic-token")
        #expect(request.url?.host == "auth.wust.edu.cn")
        try await client.logout()
        await #expect { try await client.fetchStudentAvatar() } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func avatarAbsenceAndExpiredAuthSessionAreDistinct() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        #expect(try await client.fetchStudentAvatar() == nil)
        LoginTestServer.shared.update { $0.avatarLoginRequired = true }
        await #expect { try await client.fetchStudentAvatar() } throws: { ($0 as? WUSTFailure)?.code == .expired }
        #expect(isAuthenticated(try await client.ensureSession()))
    }

    @Test func avatarRejectsMalformedImageAndBusinessFailure() throws {
        #expect(throws: StudentAvatarError.invalidImage) {
            try StudentAvatarService.avatar(from: Data(#"{"code":"0","datas":{"headImageIcon":"aGVsbG8="}}"#.utf8))
        }
        #expect(throws: StudentAvatarError.authenticationRequired) {
            try StudentAvatarService.avatar(from: Data(#"{"code":"2106040302"}"#.utf8))
        }
        #expect(throws: StudentAvatarError.rejected("failure")) {
            try StudentAvatarService.avatar(from: Data(#"{"code":"failure"}"#.utf8))
        }
    }

    @Test func missingSessionRequiresLoginWithoutNetwork() async throws {
        let client = try testClient()
        guard case .loginRequired = try await client.ensureSession() else { Issue.record("Expected loginRequired"); return }
        #expect(LoginTestServer.shared.requests().isEmpty)
    }

    @Test func adoptedSessionIsVerifiedAndReused() async throws {
        let client = try testClient()
        #expect(isAuthenticated(try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])))
        #expect(isAuthenticated(try await client.ensureSession()))
        #expect(try await client.fetchStudentInfo().studentID == "test-account")
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.host == "bkjx.wust.edu.cn" })
    }

    @Test func phoneUsernameAcceptsAuthenticatedStudentSession() async throws {
        let client = try testClient(username: "13800000000")
        #expect(isAuthenticated(try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])))
        #expect(try await client.fetchStudentInfo().studentID == "test-account")
        #expect(isAuthenticated(try await client.ensureSession()))
        // A valid adopted session is reused without another auth request or SMS send.
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.host == "bkjx.wust.edu.cn" && $0.httpMethod == "GET" })
    }

    @Test func offlineDoesNotDiscardAnExistingSession() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        LoginTestServer.shared.update { $0.offline = true }
        await #expect { try await client.ensureSession() } throws: { ($0 as? WUSTFailure)?.reason == .network(.notConnectedToInternet) }
        LoginTestServer.shared.update { $0.offline = false }
        #expect(isAuthenticated(try await client.ensureSession()))
    }

    @Test func expiredSessionRequiresLoginWithoutLegacyFallback() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        LoginTestServer.shared.update { $0.blankPageRedirect = true }
        guard case .loginRequired = try await client.ensureSession() else { Issue.record("Expired session reused"); return }
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.host == "bkjx.wust.edu.cn" })
    }

    @Test func unknownCheckPageIsAnErrorRatherThanLoginRequired() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let pages = ["unexpected response", "<script>setTimeout(showNotice, 500)</script>",
                     "<script>const text = '系统维护';</script><p>未知页面</p>"]
        for page in pages {
            LoginTestServer.shared.update { $0.blankPageBody = page }
            await #expect { try await client.ensureSession() } throws: { ($0 as? WUSTFailure)?.code == .unexpectedContent }
        }
        #expect(LoginTestServer.shared.count("/authserver/login") == 0)
        LoginTestServer.shared.update { $0.blankPageBody = "" }
        #expect(isAuthenticated(try await client.ensureSession()))
    }

    @Test func simultaneousCredentialRequestsShareOneAccountLogin() async throws {
        let client = try testClient()
        #expect(client.belongs(to: "test-account"))
        #expect(!client.belongs(to: "another"))
        try await confirmation("one credential operation") { called in
            try await withThrowingTaskGroup(of: Bool.self) { group in
                for _ in 0..<3 {
                    group.addTask {
                        try await client.run(kind: .credential) {
                            called()
                            try await Task.sleep(for: .milliseconds(30))
                            return .schoolAuthenticated
                        }.isSignedIn
                    }
                }
                for try await signedIn in group { #expect(signedIn) }
            }
        }
    }

    @Test func existingSchoolLoginDoesNotSubmitAnotherCredential() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        #expect(try await client.loginWithAuthServer(password: "unused", destination: .library).isSignedIn)
        let result = try await client.loginWithPasskey(binding: .init(userID: "fixture", deviceID: "fixture")) { _ in
            Issue.record("A valid session must not invoke the authenticator")
            throw CancellationError()
        }
        #expect(result.isSignedIn)
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.host == "bkjx.wust.edu.cn" })
    }

    @Test func concurrentChecksShareOneRequest() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let before = LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp")
        LoginTestServer.shared.update { $0.delay = 0.05 }
        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 { group.addTask { isAuthenticated(try await client.ensureSession()) } }
            var results: [Bool] = []
            for try await result in group { results.append(result) }
            return results
        }
        #expect(results.count == 12 && results.allSatisfy { $0 })
        #expect(LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp") == before + 1)
    }

    @Test func logoutCancelsCheckAndCannotReviveSession() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let before = LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp")
        LoginTestServer.shared.update { $0.delay = 0.05 }
        let task = Task { try await client.ensureSession() }
        try await waitUntil { LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp") > before }
        try await client.logout()
        if case .success = await task.result { Issue.record("Logged-out request returned success") }
        guard case .loginRequired = try await client.ensureSession() else { Issue.record("Old task revived session"); return }
    }

    @Test func studentInfoExpiryDuringTermLookupInvalidatesTeaching() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        LoginTestServer.shared.update { $0.studentInfoStatus = 401 }
        do {
            _ = try await client.fetchAcademicTerms()
            Issue.record("Expected student info to require authentication")
        } catch let failure as WUSTFailure { #expect(failure.code == .expired) }
        #expect(LoginTestServer.shared.count("/jsxsd/xskb/xskb_list.do") == 0)
        guard case .loginRequired = try await client.ensureSession() else {
            Issue.record("A successful blank page check must not revive an expired session")
            return
        }
    }

    @Test(arguments: ["renewal", "terms", "identity"])
    func boundClientDropsChangedIdentityBeforeReadingAnotherAccount(_ stage: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         allowsIPv6: true, requireMatchingStudentID: true)
        let cookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/authserver", .name: "CASTGC", .value: "fixture"
        ]))
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), cookie])
        let server = LoginTestServer.shared
        server.update {
            $0.studentID = "another-account"
            if stage == "renewal" { $0.blankPageRedirect = true; $0.teachingCASStatus = 200 }
        }
        await #expect {
            switch stage {
            case "renewal": _ = try await client.ensureSession()
            case "terms": _ = try await client.fetchAcademicTerms()
            default: _ = try await client.fetchIdentityQRCode()
            }
        } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        #expect(server.count("/authserver/login") == (stage == "renewal" ? 1 : 0))
        #expect(server.count("/jsxsd/xskb/xskb_list.do") == 0)
        #expect(server.count("/authserver/identityQrCode/getExIdentityQrCodePhoto.htl") == 0)
        await #expect {
            try await client.withSchoolSession { _ in true }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func boundClientRejectsWrongMaintenanceProfileWithoutDiscardingGoodJar() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LoginTestURLProtocol.self]
        let client = try WUSTLoginClient(username: "test-account", sessionConfiguration: config,
                                         allowsIPv6: true, requireMatchingStudentID: true)
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let cookie = try #require(HTTPCookie(properties: [
            .domain: "auth.wust.edu.cn", .path: "/", .name: "synthetic-sso", .value: "fixture"
        ]))
        let server = LoginTestServer.shared
        server.update { $0.blankPageStatus = 503; $0.studentID = "other" }
        await #expect {
            try await client.adoptUndergraduateWebSession([testUndergraduateCookie(), cookie])
        } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        server.update { $0.blankPageStatus = 200; $0.studentID = "test-account" }
        #expect(try await client.ensureSession().isTeachingReady)
    }

    @Test func studentInfoReadReturnsServerIdentityAndKeepsSession() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        LoginTestServer.shared.update { $0.studentID = "another-account" }
        #expect(try await client.fetchStudentInfo().studentID == "another-account")
        #expect(isAuthenticated(try await client.ensureSession()))
    }

    @Test func authenticationFailureRequiresInteractionWithoutRetryingOldEndpoints() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        await #expect {
            try await client.withUndergraduateSession(authenticationFailure: { $0 is TimetableError }) { _, _ -> String in
                throw TimetableError.authenticationRequired
            }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        guard case .loginRequired = try await client.ensureSession() else { Issue.record("Known-invalid session reused"); return }
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.host == "bkjx.wust.edu.cn" })
    }

    @Test func libraryUsesCASEvenWhenUndergraduateSessionIsInvalid() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        LoginTestServer.shared.update { $0.blankPageRedirect = true }
        guard case .loginRequired = try await client.ensureSession() else {
            Issue.record("Expected the undergraduate session to be invalid")
            return
        }
        let teachingChecks = LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp")
        await #expect { try await client.fetchLibraryDashboard() } throws: { ($0 as? WUSTFailure)?.code == .siteLogin }
        #expect(LoginTestServer.shared.count("/jsxsd/framework/blankPage.jsp") == teachingChecks)
        #expect(LoginTestServer.shared.count("/authserver/login") == 1)
        #expect(LoginTestServer.shared.requests().allSatisfy { $0.url?.path.contains("/v1/tickets") != true })
    }

    @Test func aNewClientDoesNotInheritAnotherClientsSession() async throws {
        let first = try testClient()
        _ = try await first.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let second = try testClient()
        guard case .loginRequired = try await second.ensureSession() else { Issue.record("Sessions were shared"); return }
        #expect(isAuthenticated(try await first.ensureSession()))
    }
}

private final class SessionDiagnosticRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [LoginSessionDiagnostic] = []
    func record(_ event: LoginSessionDiagnostic) { lock.lock(); defer { lock.unlock() }; values.append(event) }
    func snapshot() -> [LoginSessionDiagnostic] { lock.lock(); defer { lock.unlock() }; return values }
}

extension WUSTLoginClientTests {
    @Test func displayAndIdentityUseOneVerifiedMobileProfile() async throws {
        let client = try testClient()
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
        let server = LoginTestServer.shared
        server.update { $0.profileImage = image }
        _ = try await client.fetchIdentityQRCode()
        let display = try await client.fetchStudentDisplayProfile()
        #expect(display.nickname == "测试昵称")
        #expect(display.avatar == Data(base64Encoded: image))
        #expect(server.count("/personalInfo/personalInfo/mobile/queryPersonalInfo") == 1)
        #expect(server.count("/personalInfo/UserData/user/queryUserData") == 0)
        server.update { $0.studentID = "another-student" }
        await #expect { try await client.fetchStudentDisplayProfile() } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
    }
}
