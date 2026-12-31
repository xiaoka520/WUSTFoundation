import Foundation

// The actor owns this value. A replacement or reset always closes the old transport.
struct SessionManager {
    enum SignInState { case signedOut, schoolOnly, teachingReady }

    private(set) var session: URLSession
    private(set) var signInState: SignInState = .signedOut
    private(set) var teachingInvalidated = false

    // Only the first reads following verified WebKit cookie adoption may reuse this snapshot.
    struct VerifiedReads {
        let cookie: String
        let info: StudentInfo
        let verifiedAt = Date()
        func isFresh(at now: Date) -> Bool { (0..<30).contains(now.timeIntervalSince(verifiedAt)) }
        var timetable: TimetableService.Entry?
        var exams: ExamForm?
    }
    var reads: VerifiedReads?
    var loginUserAgent: String?
    var serviceTickets: [SchoolLoginDestination: Task<Bool, Error>] = [:]
    var preparedServices: Set<SchoolLoginDestination> = []

    private mutating func clearTickets() {
        loginUserAgent = nil
        for task in serviceTickets.values { task.cancel() }
        serviceTickets.removeAll()
        preparedServices.removeAll()
    }

    var verifiedSiteStudentID: String?
    var loginAvatar: (date: Date, data: Data)?
    var courseDirectory: (date: Date, uid: String, courses: [ChaoxingCourse])?

    mutating func replace(with replacement: URLSession, state: SignInState) {
        reads = nil
        loginAvatar = nil
        courseDirectory = nil
        clearTickets()
        verifiedSiteStudentID = nil
        session.invalidateAndCancel()
        session = replacement
        signInState = state
        teachingInvalidated = false
    }

    mutating func replaceTransport(with replacement: URLSession) {
        reads = nil
        loginAvatar = nil
        courseDirectory = nil
        session.finishTasksAndInvalidate()
        session = replacement
    }

    mutating func invalidateTeaching() { reads = nil; teachingInvalidated = true }
    mutating func markSchoolOnly() { reads = nil; signInState = .schoolOnly }

    mutating func markTeachingReady() {
        signInState = .teachingReady
        teachingInvalidated = false
    }

    mutating func markSchoolSessionExpired() {
        reads = nil
        loginAvatar = nil
        courseDirectory = nil
        clearTickets()
        verifiedSiteStudentID = nil
        signInState = .signedOut
        teachingInvalidated = true
    }
}

extension WUSTLoginClient {
    /// 检查现有会话并返回当前可用的认证状态。校园登录有效时教务会话仍可能不可用。
    public func ensureSession() async throws -> WUSTLoginResult {
        do { return try await ensureSessionCore() }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func ensureSessionCore() async throws -> WUSTLoginResult {
        sessions.reads = nil
        return try await run(kind: .check) { try await self.checkWithTransportRecovery() }
    }

    private func checkWithTransportRecovery() async throws -> WUSTLoginResult {
        let generation = version
        let transport = sessions.session
        do {
            return try await checkSession()
        } catch {
            try checkSessionFailure(error, generation: generation)
            guard try repairTransport(after: error, using: transport) else { throw error }
            do { return try await checkSession() }
            catch {
                try checkSessionFailure(error, generation: generation)
                throw error
            }
        }
    }

    /// Preserve the matching HTTP profile alongside the account's encrypted cookie snapshot.
    public var schoolLoginUserAgent: String? { sessions.loginUserAgent }

    /// Import saved cookies through the same server checks as a WebKit login.
    public func adoptUndergraduateWebSession(_ cookies: [HTTPCookie], loginUserAgent: String? = nil) async throws -> WUSTLoginResult {
        do { return try await adoptUndergraduateWebSessionCore(cookies, loginUserAgent: loginUserAgent) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func adoptUndergraduateWebSessionCore(_ cookies: [HTTPCookie], loginUserAgent: String? = nil) async throws -> WUSTLoginResult {
        try await run(kind: .login) {
            try await self.validateUndergraduateWebSession(cookies, loginUserAgent: loginUserAgent)
        }
    }

    /// Exchange saved school SSO cookies for a fresh teaching session over HTTP.
    /// Ignores old teaching and library cookies. A verified school-only session
    /// does not imply teaching access. No browser or credential login is attempted.
    public func exchangeSchoolCookiesForTeachingSession(
        _ cookies: [HTTPCookie], loginUserAgent: String? = nil
    ) async throws -> WUSTLoginResult {
        do { return try await exchangeSchoolCookiesForTeachingSessionCore(cookies, loginUserAgent: loginUserAgent) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func exchangeSchoolCookiesForTeachingSessionCore(
        _ cookies: [HTTPCookie], loginUserAgent: String? = nil
    ) async throws -> WUSTLoginResult {
        let school = Self.savedSchoolCookies(cookies)
        return try await run(kind: .login, cancelOnCallerCancellation: true) {
            try await self.validateUndergraduateWebSession(school, exchangeTicket: true, loginUserAgent: loginUserAgent)
        }
    }

    /// 目标站点已校验的学号，禁止写入日志。
    public var verifiedSiteStudentID: String? { sessions.verifiedSiteStudentID }

    /// Try a verified account's CAS ticket in a separate, initially empty client.
    /// No password, teaching cookies or personal-center responses are transferred.
    public func tryChaoxingSSO(from source: WUSTLoginClient) async throws -> Bool {
        do { return try await tryChaoxingSSOCore(from: source) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func tryChaoxingSSOCore(from source: WUSTLoginClient) async throws -> Bool {
        try await tryChaoxingSSO(from: source) { candidate in
            _ = try await ChaoxingInbox().send(URLRequest(url: ChaoxingInbox.entry), using: candidate)
        }
    }

    func tryChaoxingSSO(from source: WUSTLoginClient,
                        establish: @Sendable (URLSession) async throws -> Void) async throws -> Bool {
        guard username == source.username else { throw WUSTLoginClientError.studentIDMismatch }
        let generation = version
        guard let (sourceVersion, cookies) = await source.verifiedCASCookies() else { return false }
        try checkActive(generation)
        try requireIdleOperation()
        guard sessions.signInState == .signedOut else { return false }
        let candidate = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
        var accepted = false
        defer { if !accepted { candidate.invalidateAndCancel() } }
        guard let jar = candidate.configuration.httpCookieStorage else { return false }
        for cookie in cookies { jar.setCookie(cookie) }
        do {
            try await establish(candidate)
        } catch ChaoxingInboxError.loginForm, ChaoxingInboxError.authenticationRequired {
            return false
        }
        try await source.checkActive(sourceVersion)
        try checkActive(generation)
        try requireIdleOperation()
        guard jar.cookies?.contains(where: { $0.domain.hasSuffix(".chaoxing.com") }) == true else { return false }
        version += 1
        sessions.replace(with: candidate, state: .schoolOnly)
        accepted = true
        return true
    }

    private func verifiedCASCookies() -> (Int, [HTTPCookie])? {
        let login = URL(string: "https://auth.wust.edu.cn/authserver/login")!
        guard !loggingOut, sessions.verifiedSiteStudentID == username,
              let cookies = sessions.session.configuration.httpCookieStorage?.cookies(for: login),
              cookies.contains(where: { $0.name == "CASTGC" && !$0.value.isEmpty }) else { return nil }
        return (version, cookies)
    }

    private static func savedSchoolCookies(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
        cookies.filter {
            let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return (domain == "auth.wust.edu.cn" || domain == "wust.edu.cn")
                && ($0.expiresDate.map { $0 > .now } ?? true)
        }
    }

    /// Revalidate a saved personal-center session on a fresh client. A ticket
    /// alone cannot establish identity. Never import teaching or third-party cookies.
    public func restorePersonalCenterSession(_ cookies: [HTTPCookie], loginUserAgent: String? = nil) async throws -> Bool {
        do { return try await restorePersonalCenterSessionCore(cookies, loginUserAgent: loginUserAgent) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func restorePersonalCenterSessionCore(_ cookies: [HTTPCookie], loginUserAgent: String? = nil) async throws -> Bool {
        try await restoreProfile(cookies, loginUserAgent: loginUserAgent, checkCAS: false)
    }

    /// Independently check CAS after a site rejects its own session. False means there
    /// are no school credentials or CAS itself returned its login form. Never submit a
    /// credential here. A successful callback still requires the matching profile ID.
    public func restoreSchoolSSOSession(_ cookies: [HTTPCookie], loginUserAgent: String? = nil) async throws -> Bool {
        do { return try await restoreSchoolSSOSessionCore(cookies, loginUserAgent: loginUserAgent) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func restoreSchoolSSOSessionCore(_ cookies: [HTTPCookie], loginUserAgent: String? = nil) async throws -> Bool {
        try await restoreProfile(cookies, loginUserAgent: loginUserAgent, checkCAS: true)
    }

    private func restoreProfile(_ cookies: [HTTPCookie], loginUserAgent: String?, checkCAS: Bool) async throws -> Bool {
        guard sessions.signInState == .signedOut else { throw WUSTLoginClientError.operationInProgress }
        let allowed = Self.savedSchoolCookies(cookies)
        guard allowed.contains(where: { $0.name != "MULTIFACTOR_BROWSER_FINGERPRINT" && !$0.value.isEmpty }) else { return false }
        let result = try await run(kind: .login, cancelOnCallerCancellation: true) {
            let restored = try await self.adoptVerifiedSite(cookies: allowed, pendingID: nil,
                                                           loginUserAgent: loginUserAgent, checkCAS: checkCAS)
            return restored ? .schoolAuthenticated : .loginRequired
        }
        return result.isSignedIn
    }

    // Site renewals have their own cookie jar. A verified personal-center ID avoids
    // requesting a second credential assertion just to look up the teaching ID.
    private func adoptVerifiedSite(cookies: [HTTPCookie], pendingID: UUID?, source: URLSession? = nil,
                                   loginUserAgent: String? = nil, checkCAS: Bool = false) async throws -> Bool {
        let generation = version
        let candidate = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
        var accepted = false
        defer { if !accepted { candidate.invalidateAndCancel() } }
        try UndergraduateAuthService().importSessionCookies(cookies, into: candidate, diagnostics: sessionDiagnostics)
        let agent = loginUserAgent ?? AuthServerRequestHeaders.userAgent
        if checkCAS {
            guard let request = SchoolServiceTicket.request(for: .personalCenter, userAgent: agent) else {
                throw AuthServerLoginError.invalidInput
            }
            let landed = try await SchoolServiceTicket.exchange(request, for: .personalCenter, using: candidate)
            try checkActive(generation)
            guard landed else { return false }
        }
        var fields: PersonalCenterService.Profile
        do {
            fields = try await PersonalCenterService().profile(using: candidate, includeAvatar: true)
        } catch PersonalCenterError.authenticationRequired where !checkCAS {
            return false
        }
        try checkActive(generation)
        if let pendingID, authentication.pendingReAuth?.id != pendingID { throw CancellationError() }
        guard let id = fields.accountSetting?.userid, !id.isEmpty else {
            if checkCAS { throw WUSTOperation.login.issue(.inconsistent, "profile") }
            return false
        }
        guard id == username else { throw WUSTLoginClientError.studentIDMismatch }
        if let from = source?.configuration.httpCookieStorage, let to = candidate.configuration.httpCookieStorage {
            ChaoxingInbox.copySessionCookies(from: from, to: to)
            NoticeService.copyCampusCookies(from: from, to: to)
        }
        version += 1
        authentication.cancelAll()
        sessions.replace(with: candidate, state: .schoolOnly)
        sessions.verifiedSiteStudentID = id
        sessions.loginUserAgent = agent
        // The mobile profile already carries the same image as queryUserData.
        // Never keep its large base64 string in the shared profile task.
        if let avatar = StudentAvatarService.optionalImage(fields.headImageIcon) {
            let stamp = Date()
            fields.avatarData = avatar
            sessions.loginAvatar = (stamp, avatar)
            Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                await self?.expireLoginAvatar(stamp)
            }
        }
        fields.headImageIcon = nil
        rememberProfile(ProfileRead(consumers: [], transport: candidate, task: Task { [fields] in fields }))
        accepted = true
        return true
    }

    func completeSchoolLogin(
        using authenticatedSession: URLSession,
        requiringPendingReAuthID requiredID: UUID? = nil,
        destination: SchoolLoginDestination = .teaching,
        loginUserAgent: String = AuthServerRequestHeaders.userAgent
    ) async throws -> WUSTLoginResult {
        let initialCookies = authenticatedSession.configuration.httpCookieStorage?.cookies ?? []
        if verifySiteLoginWithProfile, destination != .teaching {
            let generation = version
            if try await adoptVerifiedSite(cookies: initialCookies, pendingID: requiredID, source: authenticatedSession,
                                           loginUserAgent: loginUserAgent) {
                return .schoolAuthenticated
            }
            try checkActive(generation)
        }
        let hasPortalSession = initialCookies.contains {
            ["portal.wust.edu.cn", "portaltest.wust.edu.cn"].contains(
                $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            )
        }
        let hasTeachingCookie = initialCookies.contains {
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == "bkjx.wust.edu.cn" &&
                LoginSessionDiagnostic.scope($0).appliesToStudentInfo
        }
        if (hasPortalSession || destination != .teaching) && !hasTeachingCookie {
            let expectedVersion = version
            if let requiredID, authentication.pendingReAuth?.id != requiredID { throw CancellationError() }
            // The first CAS submission has already succeeded. A second service may
            // receive a new ticket, but must never resubmit the password or passkey.
            do { try await UndergraduateAuthService().establishSession(using: authenticatedSession, userAgent: loginUserAgent) }
            catch where Self.canDeferTeachingSession(error) { ParsingDiagnostics.recordFallback(error) }
            try checkActive(expectedVersion)
            if let requiredID, authentication.pendingReAuth?.id != requiredID { throw CancellationError() }
        }
        let cookies = authenticatedSession.configuration.httpCookieStorage?.cookies ?? []
        let result = try await validateUndergraduateWebSession(cookies, loginUserAgent: loginUserAgent,
                                                                requiringPendingReAuthID: requiredID)
        // Only the internal login flow can transfer third-party cookies.
        if let source = authenticatedSession.configuration.httpCookieStorage,
           let target = sessions.session.configuration.httpCookieStorage {
            ChaoxingInbox.copySessionCookies(from: source, to: target)
            NoticeService.copyCampusCookies(from: source, to: target)
        }
        return result
    }

    func validateUndergraduateWebSession(_ cookies: [HTTPCookie], exchangeTicket: Bool = false,
                                         loginUserAgent: String? = nil,
                                         requiringPendingReAuthID requiredID: UUID? = nil) async throws -> WUSTLoginResult {
        let expectedVersion = version
        let candidate = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
        var accepted = false
        defer { if !accepted { candidate.invalidateAndCancel() } }
        let auth = UndergraduateAuthService()
        try auth.importSessionCookies(cookies, into: candidate, diagnostics: sessionDiagnostics)
        var verified: SessionManager.VerifiedReads?
        var verifiedProfileID: String?
        let result: WUSTLoginResult
        do {
            if exchangeTicket {
                guard Self.hasSchoolCookies(in: candidate) else { throw WUSTLoginClientError.notAuthenticated }
                try await auth.establishSession(using: candidate, userAgent: loginUserAgent)
                try checkActive(expectedVersion)
            } else {
                try auth.requireImportedTeachingCookie(cookies, in: candidate, diagnostics: sessionDiagnostics)
            }
            let reads = try await validateTeachingSession(using: candidate, expectedVersion: expectedVersion)
            if reuseTeachingReads { verified = reads }
            result = .authenticated(cookie: reads.cookie)
        } catch where Self.canDeferTeachingSession(error) && Self.hasSchoolCookies(in: candidate) {
            try checkActive(expectedVersion)
            // Confirm SSO independently. A teaching error or a Cookie alone cannot prove sign-in.
            do { verifiedProfileID = try await confirmProfile(using: candidate) }
            catch PersonalCenterError.authenticationRequired {
                try checkActive(expectedVersion)
                throw WUSTLoginClientError.notAuthenticated
            }
            result = .schoolAuthenticated
        }
        try checkActive(expectedVersion)
        // A cancelled or replaced challenge must not adopt a session it started.
        if let requiredID, authentication.pendingReAuth?.id != requiredID { throw CancellationError() }

        version += 1
        authentication.cancelAll()
        let state: SessionManager.SignInState
        if case .schoolAuthenticated = result { state = .schoolOnly }
        else { state = .teachingReady }
        sessions.replace(with: candidate, state: state)
        sessions.loginUserAgent = loginUserAgent ?? AuthServerRequestHeaders.userAgent
        sessions.verifiedSiteStudentID = verifiedProfileID
        sessions.reads = verified
        accepted = true
        return result
    }

    // Credential labels can be phone numbers. Only a host that already knows the
    // verified student ID opts in to binding all identity-bearing reads to that ID.
    nonisolated func checkStudentID(_ id: String?) throws {
        guard requireMatchingStudentID else { return }
        guard let id, !id.isEmpty else { throw WUSTOperation.login.issue(.missing, "accountSetting.userid") }
        guard id == username else { throw WUSTLoginClientError.studentIDMismatch }
    }

    nonisolated func checkedStudentInfo(cookie: String, using session: URLSession,
                                      diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> StudentInfo {
        let info = try await StudentInfoService().fetchStudentInfoCore(cookie: cookie, using: session, diagnostics: diagnostics)
        try checkStudentID(info.studentID)
        return info
    }

    private func confirmProfile(using session: URLSession) async throws -> String? {
        let id = try await PersonalCenterService().profile(using: session).accountSetting?.userid
        try checkStudentID(id)
        return id
    }

    // A rejected candidate cannot replace a good session. A mismatch on the live
    // transport, however, invalidates its cookies and all outstanding reads.
    private func checkSessionFailure(_ error: Error, generation: Int) throws {
        try checkActive(generation)
        if requireMatchingStudentID, case WUSTLoginClientError.studentIDMismatch = error {
            discardAuthenticatedSession()
            throw error
        }
    }

    private func validateTeachingSession(using session: URLSession, expectedVersion: Int) async throws -> SessionManager.VerifiedReads {
        let cookie = try await UndergraduateAuthService().currentSessionCookieCore(using: session, diagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        let info = try await checkedStudentInfo(cookie: cookie, using: session, diagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        return .init(cookie: cookie, info: info)
    }

    var verifiedReads: SessionManager.VerifiedReads? {
        guard let reads = sessions.reads else { return nil }
        guard !loggingOut, sessions.signInState == .teachingReady, !sessions.teachingInvalidated,
              reads.isFresh(at: .now) else {
            sessions.reads = nil
            return nil
        }
        do {
            if try UndergraduateAuthService().readCookie(using: sessions.session) == reads.cookie { return reads }
        } catch {
            ParsingDiagnostics.recordFallback(error)
        }
        // Discard only the cached read, never the account's CAS credential.
        sessions.reads = nil
        return nil
    }

    private static func hasSchoolCookies(in session: URLSession) -> Bool {
        let login = URL(string: "https://auth.wust.edu.cn/authserver/login")!
        let personalCenter = URL(string: "https://auth.wust.edu.cn/personalInfo/personalMobile/index.html")!
        let storage = session.configuration.httpCookieStorage
        return [login, personalCenter].contains { url in
            storage?.cookies(for: url)?.contains {
                $0.name != "MULTIFACTOR_BROWSER_FINGERPRINT" && !$0.value.isEmpty
            } == true
        }
    }

    private static func isTeachingOutage(_ error: any Error) -> Bool {
        switch error {
        case UndergraduateAuthServiceError.systemUnavailable, UndergraduateAuthServiceError.remoteSystemError:
            return true
        case UndergraduateAuthServiceError.unexpectedStatusCode(let status),
             StudentInfoServiceError.unexpectedStatusCode(let status):
            return (500..<600).contains(status)
        default:
            return false
        }
    }

    private static func isExpiredTeachingSession(_ error: any Error) -> Bool {
        switch error {
        case UndergraduateAuthServiceError.cookieMissing,
             UndergraduateAuthServiceError.cookieLostDuringValidation,
             UndergraduateAuthServiceError.sessionRedirected,
             UndergraduateAuthServiceError.invalidSession,
             StudentInfoServiceError.authenticationRequired:
            return true
        default:
            return false
        }
    }

    private static func canDeferTeachingSession(_ error: any Error) -> Bool {
        switch error {
        case UndergraduateAuthServiceError.teachingCookieNotReceived,
             UndergraduateAuthServiceError.teachingCookieScopeMismatch,
             AuthServerLoginError.teachingSessionNotEstablished:
            return true
        default:
            return isTeachingOutage(error) || isExpiredTeachingSession(error)
        }
    }

    /// 查询当前账号的学籍信息。仅在同一账号范围内缓存结果。
    public func fetchStudentInfo() async throws -> StudentInfo {
        do { return try await fetchStudentInfoCore() }
        catch { throw WUSTOperation.teaching.outward(error) }
    }

    func fetchStudentInfoCore() async throws -> StudentInfo {
        if let reads = verifiedReads { return reads.info }
        let expectedVersion = version
        let diagnostics = sessionDiagnostics
        let info = try await withUndergraduateSessionCore { cookie, session in
            try await self.checkedStudentInfo(cookie: cookie, using: session, diagnostics: diagnostics)
        }
        try checkActive(expectedVersion)
        return info
    }

    /// 查询当前账号的学籍信息。仅在同一账号范围内缓存结果。
    public func fetchStudentInfo(includeAvatar: Bool) async throws -> StudentInfo {
        do { return try await fetchStudentInfoCore(includeAvatar: includeAvatar) }
        catch { throw WUSTOperation.teaching.outward(error) }
    }

    func fetchStudentInfoCore(includeAvatar: Bool) async throws -> StudentInfo {
        let expectedVersion = version
        var info = try await fetchStudentInfo()
        if includeAvatar { info.avatarData = try await fetchStudentAvatarCore() }
        try checkActive(expectedVersion)
        return info
    }

    private func expireLoginAvatar(_ stamp: Date) {
        if sessions.loginAvatar?.date == stamp { sessions.loginAvatar = nil }
    }

    /// 获取头像数据。不要将图片或带凭证的地址写入日志。
    public func fetchStudentAvatar() async throws -> Data? {
        do { return try await fetchStudentAvatarCore() }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchStudentAvatarCore() async throws -> Data? {
        try checkActive(version)
        if let avatar = sessions.loginAvatar {
            sessions.loginAvatar = nil
            if (0..<30).contains(Date().timeIntervalSince(avatar.date)), sessions.verifiedSiteStudentID == username {
                return avatar.data
            }
        }
        return try await withPersonalSession { session in
            try await StudentAvatarService().fetchAvatarCore(using: session)
        }
    }

    /// 在当前账号的教务会话中执行请求。不要保存闭包接收的 Cookie 供其他账号复用。
    public func withUndergraduateSession<Value: Sendable>(
        authenticationFailure: @Sendable (any Error) -> Bool = { _ in false },
        perform request: @Sendable (String, URLSession) async throws -> Value
    ) async throws -> Value {
        do { return try await withUndergraduateSessionCore(authenticationFailure: authenticationFailure, perform: request) }
        catch { throw WUSTOperation.teaching.outward(error) }
    }

    func withUndergraduateSessionCore<Value: Sendable>(
        authenticationFailure: @Sendable (any Error) -> Bool = { _ in false },
        perform request: @Sendable (String, URLSession) async throws -> Value
    ) async throws -> Value {
        try await teachingRead(reuse: false, authenticationFailure: authenticationFailure, perform: request)
    }

    func teachingRead<Value: Sendable>(
        reuse: Bool = true,
        authenticationFailure: @Sendable (any Error) -> Bool,
        perform request: @Sendable (String, URLSession) async throws -> Value
    ) async throws -> Value {
        let expectedVersion = version
        let cookie: String
        if reuse, let reads = verifiedReads {
            cookie = reads.cookie
        } else {
            switch try await ensureSession() {
            case .authenticated(let value): cookie = value
            case .schoolAuthenticated: throw WUSTLoginClientError.teachingSessionUnavailable
            case .loginRequired: throw WUSTLoginClientError.notAuthenticated
            }
        }
        try checkActive(expectedVersion)
        let transport = sessions.session
        do {
            let value = try await request(cookie, transport)
            try checkActive(expectedVersion)
            return value
        } catch {
            try checkSessionFailure(error, generation: expectedVersion)
            // Caller-provided operations may have side effects. Repair for the next call only.
            do { _ = try repairTransport(after: error, using: transport) }
            catch { ParsingDiagnostics.recordFallback(error) }
            if authenticationFailure(error) {
                sessions.invalidateTeaching()
                throw WUSTLoginClientError.notAuthenticated
            }
            // Several queries load student info before their own page. Preserve
            // its public error while invalidating the same teaching session.
            if case StudentInfoServiceError.authenticationRequired = error {
                sessions.invalidateTeaching()
            }
            throw error
        }
    }

    func withPersonalSession<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        try await withSchoolSessionCore(perform: request)
    }

    /// Uses a previously confirmed school session without probing teaching availability.
    /// Suitable for school-cookie snapshots and independent personal-center services.
    /// The request must validate its own site's response; this is not a session refresh.
    public func withSchoolSession<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        do { return try await withSchoolSessionCore(perform: request) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func withSchoolSessionCore<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        guard sessions.signInState != .signedOut else { throw WUSTLoginClientError.notAuthenticated }
        return try await withSiteSession(perform: request)
    }

    // Each site validates its own session and can use the shared SSO cookies.
    func withSiteSession<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        let expectedVersion = version
        try checkActive(expectedVersion)
        let transport = sessions.session
        do {
            let value = try await request(transport)
            try checkActive(expectedVersion)
            return value
        } catch {
            try checkSessionFailure(error, generation: expectedVersion)
            // Caller-provided operations may have side effects. Repair for the next call only.
            do { _ = try repairTransport(after: error, using: transport) }
            catch { ParsingDiagnostics.recordFallback(error) }
            throw error
        }
    }

    private func checkSession() async throws -> WUSTLoginResult {
        let expectedVersion = version
        if sessions.signInState == .schoolOnly {
            return try await retryTeachingSession(expectedVersion: expectedVersion, requiresCAS: sessions.teachingInvalidated)
        }
        if sessions.teachingInvalidated {
            return try await recoverExpiredTeachingSession(expectedVersion: expectedVersion)
        }
        do {
            let cookie = try await UndergraduateAuthService().currentSessionCookieCore(using: sessions.session, diagnostics: sessionDiagnostics)
            try checkActive(expectedVersion)
            return .authenticated(cookie: cookie)
        } catch where Self.isTeachingOutage(error) && Self.hasSchoolCookies(in: sessions.session) {
            let teachingError = error
            try checkActive(expectedVersion)
            do { _ = try await confirmProfile(using: sessions.session) }
            catch PersonalCenterError.authenticationRequired {
                try checkActive(expectedVersion)
                throw teachingError
            }
            try checkActive(expectedVersion)
            sessions.markSchoolOnly()
            return .schoolAuthenticated
        } catch where Self.isExpiredTeachingSession(error) {
            return try await recoverExpiredTeachingSession(expectedVersion: expectedVersion)
        }
    }

    private func recoverExpiredTeachingSession(expectedVersion: Int) async throws -> WUSTLoginResult {
        try checkActive(expectedVersion)
        sessions.invalidateTeaching()
        guard sessions.signInState == .teachingReady, Self.hasSchoolCookies(in: sessions.session) else {
            // A later explicit credential request must not keep checking an
            // invalid teaching cookie when no school credentials remain.
            sessions.markSchoolSessionExpired()
            return .loginRequired
        }
        return try await retryTeachingSession(expectedVersion: expectedVersion, requiresCAS: true)
    }

    private func retryTeachingSession(expectedVersion: Int, requiresCAS: Bool = false) async throws -> WUSTLoginResult {
        let current = sessions.session
        var sawLoginForm = false
        do {
            if !requiresCAS {
                do {
                    let cookie = try await validateTeachingSession(using: current, expectedVersion: expectedVersion).cookie
                    sessions.markTeachingReady()
                    return .authenticated(cookie: cookie)
                } catch where Self.isExpiredTeachingSession(error) {
                    try checkActive(expectedVersion)
                }
            }
            sawLoginForm = try await !UndergraduateAuthService().exchangeTeachingTicket(
                using: current, userAgent: sessions.loginUserAgent
            )
            try checkActive(expectedVersion)
            guard !sawLoginForm else { throw UndergraduateAuthServiceError.sessionRedirected }
            let cookie = try await validateTeachingSession(using: current, expectedVersion: expectedVersion).cookie
            sessions.markTeachingReady()
            return .authenticated(cookie: cookie)
        } catch where Self.canDeferTeachingSession(error) {
            let teachingError = error
            try checkActive(expectedVersion)
            do { _ = try await confirmProfile(using: current) }
            catch PersonalCenterError.authenticationRequired {
                try checkActive(expectedVersion)
                // Neither business endpoint can revoke a valid CAS session.
                guard sawLoginForm else { throw teachingError }
                sessions.markSchoolSessionExpired()
                return .loginRequired
            }
            try checkActive(expectedVersion)
            sessions.markSchoolOnly()
            return .schoolAuthenticated
        }
    }
}
