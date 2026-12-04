import Foundation

public actor WUSTLoginClient {
    private let sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?
    private let username: String
    private let otpSecretStore: OTPSecretStore
    private let automaticOTPSleep: @Sendable (TimeInterval) async throws -> Void
    public static let otpHost = "auth.wust.edu.cn"
    private let ipv4Tunnel: IPv4Tunnel?
    private let configuration: URLSessionConfiguration
    private var session: URLSession
    private var pendingSMSLogin: (context: AuthServerSMSLoginContext, session: URLSession)?
    /// Password accepted, server demands secondary verification. Holds the same session.
    private var pendingReAuth: PendingReAuth?
    private var pendingPasswordPreparation: PasswordPreparation?
    private var pendingManualLogin: ManualSliderCaptchaSession?
    private var version = 0
    private var sessionInvalidated = false
    private var signInState: SignInState = .signedOut
    private var loggingOut = false
    private var operation: (id: UUID, kind: OperationKind, task: Task<WUSTLoginResult, Error>)?

    private enum SignInState { case signedOut, schoolOnly, teachingReady }
    private enum OperationKind { case check, login }

    /// Sendable hand-off for a value produced inside the gated `run` closure.
    private final class ResultBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? { lock.lock(); defer { lock.unlock() }; return stored }
        func set(_ value: Value) { lock.lock(); stored = value; lock.unlock() }
    }

    /// A secondary verification in progress. The session is the one that submitted the
    /// password; it stays alive until verification completes, is cancelled, or logout.
    private struct PendingReAuth {
        let id: UUID
        let session: URLSession
        var challenge: AuthServerReAuthChallenge
        /// Result of the most recent `sendReAuthSMSCode()` on this challenge.
        var lastSending: AuthServerReAuthSMSSending?
        /// Server-side OTP state, known once the method was switched to OTP.
        var otpBinding: AuthServerReAuthService.OTPBindingState?
        /// A secret imported for this challenge and awaiting local + school confirmation.
        /// Memory only; dropped with the challenge.
        var importedOTP: OTPSecret?
        /// Attempts to submit an OTP for this challenge (bounded).
        var otpAttempts = 0
    }

    private struct PasswordPreparation: Sendable {
        let id: UUID
        let session: URLSession
        let task: Task<AuthServerLoginPreparation, Error>
    }

    /// - Parameter otpSecretStore: where a *confirmed* OTP secret is kept. Default is the
    ///   Keychain, isolated by school host and this account. Inject `InMemoryOTPSecretStore`
    ///   for previews/tests. Nothing is written until the school accepted the OTP.
    /// - Parameter automaticOTPSleep: the one-second pause between automatic OTP attempts.
    ///   Default sleeps for real; tests inject an instant sleeper.
    public init(username: String, sessionConfiguration: URLSessionConfiguration = .ephemeral,
                allowsIPv6: Bool = false,
                otpSecretStore: OTPSecretStore = KeychainOTPSecretStore(),
                sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
                automaticOTPSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }) throws {
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WUSTLoginClientError.invalidConfiguration
        }
        self.sessionDiagnostics = sessionDiagnostics
        self.username = username
        self.otpSecretStore = otpSecretStore
        self.automaticOTPSleep = automaticOTPSleep
        let configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
        let tunnel = allowsIPv6 ? nil : try IPv4Tunnel(configuration: configuration)
        do { try tunnel?.apply(to: configuration) }
        catch { tunnel?.stop(); throw error }
        self.ipv4Tunnel = tunnel
        self.configuration = configuration
        self.session = Self.makeSession(configuration: configuration)
    }

    deinit {
        ipv4Tunnel?.stop()
        session.invalidateAndCancel()
        pendingSMSLogin?.session.invalidateAndCancel()
        pendingReAuth?.session.invalidateAndCancel()
        pendingPasswordPreparation?.task.cancel()
        pendingPasswordPreparation?.session.invalidateAndCancel()
        pendingManualLogin?.cancel()
    }

    public func ensureSession() async throws -> WUSTLoginResult {
        try await run(kind: .check) { try await self.checkSession() }
    }

    /// Fetches the form and prepares one trajectory without submitting a CAPTCHA or password.
    /// Start from the login view's task; loginWithAuthServer consumes the same session once.
    public func prepareAuthServerLogin(
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil
    ) async throws {
        guard !loggingOut, operation == nil else { throw WUSTLoginClientError.operationInProgress }
        try Task.checkCancellation()
        clearPendingManualLogin()
        clearPendingReAuth()
        let expectedVersion = version
        let pending: PasswordPreparation
        if let existing = pendingPasswordPreparation { pending = existing }
        else {
            clearPendingSMSLogin()
            let candidate = Self.makeSession(configuration: configuration)
            let task = Task { try await AuthServerLoginService().prepare(using: candidate, diagnostics: diagnostics) }
            pending = PasswordPreparation(id: UUID(), session: candidate, task: task)
            pendingPasswordPreparation = pending
        }
        do {
            _ = try await withTaskCancellationHandler {
                try await pending.task.value
            } onCancel: {
                pending.task.cancel()
                pending.session.invalidateAndCancel()
            }
            try checkActive(expectedVersion)
        } catch {
            if pendingPasswordPreparation?.id == pending.id { clearPendingPasswordPreparation() }
            throw error
        }
    }

    /// Discards unused preparation when the login view closes or switches methods.
    public func cancelAuthServerLoginPreparation() {
        clearPendingPasswordPreparation()
    }

    /// Creates a user-operated CAPTCHA session. Its view loads the form/challenge without a password.
    public func prepareManualAuthServerLogin() throws -> ManualSliderCaptchaSession {
        guard !loggingOut, operation == nil else { throw WUSTLoginClientError.operationInProgress }
        try Task.checkCancellation()
        clearPendingPasswordPreparation()
        clearPendingSMSLogin()
        clearPendingManualLogin()
        clearPendingReAuth()
        let value = ManualSliderCaptchaSession(using: Self.makeSession(configuration: configuration))
        pendingManualLogin = value
        return value
    }

    public func cancelManualAuthServerLogin() { clearPendingManualLogin() }

    /// Continues the same session after ManualSliderCaptchaView reports server-confirmed success.
    public func loginWithManualAuthServer(password: String, verification: ManualSliderCaptchaSession) async throws -> WUSTLoginResult {
        try await withTaskCancellationHandler {
            try await run(kind: .login, cancelOnCallerCancellation: true) {
                try await self.performManualAuthServerLogin(password: password, verification: verification)
            }
        } onCancel: { verification.cancel() }
    }

    private func performManualAuthServerLogin(password: String, verification: ManualSliderCaptchaSession) async throws -> WUSTLoginResult {
        guard !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        guard pendingManualLogin?.id == verification.id else { throw WUSTLoginClientError.verificationNotPending }
        clearPendingReAuth()
        let expectedVersion = version
        // Keep the reference until completion so logout/switching modes can invalidate it immediately.
        defer {
            if pendingManualLogin?.id == verification.id { pendingManualLogin = nil }
            verification.cancel()
        }
        let completion = try await verification.complete(username: username, password: password, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        switch completion.outcome {
        case .reAuthRequired(let challenge):
            // Re-auth needs the session alive; complete() hands it over instead of cancelling.
            guard let session = await verification.detachTransport() else { throw AuthServerLoginError.loginNotCompleted }
            // Cross-actor await: logout may have run meanwhile. Never revive a stale login.
            guard !Task.isCancelled, version == expectedVersion, !loggingOut, pendingManualLogin?.id == verification.id else {
                session.invalidateAndCancel()
                throw CancellationError()
            }
            return try await continueWithReAuth(challenge, using: session)
        case .completed:
            break
        }
        return try await validateUndergraduateWebSession(completion.cookies)
    }

    /// Password login. Throws `AuthServerLoginError.reAuthRequired(challenge)` when the server
    /// demands secondary verification; the client keeps that session so the App can call
    /// `sendReAuthSMSCode()` / `submitReAuthCode(_:)` on the same client. This is a distinct,
    /// expected step, not a password error.
    public func loginWithAuthServer(password: String, maxSliderAttempts: Int = 3,
                                    diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> WUSTLoginResult {
        try await run(kind: .login) {
            try await self.performAuthServerLogin(password: password, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics)
        }
    }

    /// Signs in using an existing school passkey binding and a real WebAuthn authenticator.
    /// The authenticator owns the private key and obtains user verification; WF only exchanges
    /// the one-time assertion. Apple's associated-domain requirements still apply to the caller.
    public func loginWithPasskey(
        binding: AuthServerPasskeyBinding, applicationName: String? = nil,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> WUSTLoginResult {
        try await run(kind: .login, cancelOnCallerCancellation: true) {
            try await self.performPasskeyLogin(binding: binding, applicationName: applicationName, authenticate: authenticate)
        }
    }

    private func performPasskeyLogin(
        binding: AuthServerPasskeyBinding, applicationName: String?,
        authenticate: @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> WUSTLoginResult {
        clearPendingManualLogin()
        clearPendingSMSLogin()
        clearPendingReAuth()
        clearPendingPasswordPreparation()
        let expectedVersion = version
        let candidate = Self.makeSession(configuration: configuration)
        var retained = false
        defer { if !retained { candidate.invalidateAndCancel() } }
        let identity = try PasskeyApplicationIdentity(applicationName: applicationName)
        let outcome = try await AuthServerPasskeyService().login(binding: binding, using: candidate, userAgent: identity.userAgent, authenticate: authenticate)
        try checkActive(expectedVersion)
        if case .reAuthRequired(let challenge) = outcome {
            retained = true
            return try await continueWithReAuth(challenge, using: candidate)
        }
        return try await completeSchoolLogin(using: candidate)
    }

    private func performAuthServerLogin(password: String, maxSliderAttempts: Int,
                                        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> WUSTLoginResult {
        guard !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        guard (1...5).contains(maxSliderAttempts) else { throw SliderCaptchaError.invalidAttempts }
        clearPendingManualLogin()
        clearPendingSMSLogin()
        clearPendingReAuth()
        let expectedVersion = version
        let pending = pendingPasswordPreparation
        pendingPasswordPreparation = nil
        let candidate = pending?.session ?? Self.makeSession(configuration: configuration)
        var retained = false
        defer { if !retained { candidate.invalidateAndCancel() } }
        let service = AuthServerLoginService()
        let preparation: AuthServerLoginPreparation
        if let pending {
            preparation = try await withTaskCancellationHandler {
                try await pending.task.value
            } onCancel: {
                pending.task.cancel()
                candidate.invalidateAndCancel()
            }
        }
        else { preparation = try await service.prepare(using: candidate, diagnostics: diagnostics) }
        try checkActive(expectedVersion)
        let outcome = try await service.login(username: username, password: password, preparation: preparation, using: candidate,
                                               maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        if case .reAuthRequired(let challenge) = outcome {
            retained = true
            return try await continueWithReAuth(challenge, using: candidate)
        }
        return try await completeSchoolLogin(using: candidate)
    }

    private func continueWithReAuth(
        _ challenge: AuthServerReAuthChallenge,
        using session: URLSession
    ) async throws -> WUSTLoginResult {
        let pending = PendingReAuth(id: UUID(), session: session, challenge: challenge)
        pendingReAuth = pending
        guard challenge.availableMethods.contains(.otp),
              let secret = try? otpSecretStore.load(account: username, host: Self.otpHost) else {
            throw AuthServerLoginError.reAuthRequired(challenge)
        }
        _ = try await performSelectOTP(id: pending.id)
        // The school's clock may differ from this device's. Submit the current step's code, then
        // the next and previous steps' codes, so a clock skew of up to one step still signs in.
        // At most `maxAutomaticOTPAttempts` submissions, about one second apart (two seconds in
        // total). Transport errors, cancellation and an expired challenge propagate unchanged.
        for (attempt, stepOffset) in Self.automaticOTPStepOffsets.enumerated() {
            if attempt > 0 { try await automaticOTPSleep(Self.automaticOTPRetryDelay) }
            try checkActive(version)
            guard pendingReAuth?.id == pending.id else { throw CancellationError() }
            do {
                return try await performOTPSubmit(id: pending.id, secret: secret, persistOnSuccess: false, stepOffset: stepOffset)
            } catch OTPVerificationError.rejectedByServer {
                continue
            } catch OTPVerificationError.attemptsExhausted {
                break
            }
        }
        // The challenge stays pending: the App may show SMS / WeCom or a typed code.
        throw OTPVerificationError.rejectedByServer
    }

    private static let automaticOTPAttempts = 3
    private static let automaticOTPStepOffsets = [0, 1, -1]
    private static let automaticOTPRetryDelay: TimeInterval = 1

    public var pendingReAuthChallenge: AuthServerReAuthChallenge? { pendingReAuth?.challenge }

    /// Requests one SMS for the pending challenge. Switches the server-side method to SMS first
    /// if the page opened on another method. A cooldown is reported, not treated as success.
    public func sendReAuthSMSCode() async throws -> AuthServerReAuthSMSSending {
        try await sendReAuthCode(method: .sms)
    }

    /// Requests one Enterprise WeChat code (`reAuthType=4`) for the pending challenge and
    /// switches the server-side method to it first when needed. Secondary verification only;
    /// the code still arrives in the WeCom app and is entered with `submitReAuthCode`.
    public func sendReAuthWeComCode() async throws -> AuthServerReAuthSMSSending {
        try await sendReAuthCode(method: .weCom)
    }

    private func sendReAuthCode(method: AuthServerReAuthMethod) async throws -> AuthServerReAuthSMSSending {
        guard let id = pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) { try await self.performSendReAuth(id: id, method: method) }
        guard let sending = pendingReAuth?.lastSending else { throw WUSTLoginClientError.verificationNotPending }
        return sending
    }

    private func performSendReAuth(id: UUID, method: AuthServerReAuthMethod) async throws -> WUSTLoginResult {
        guard let pending = pendingReAuth, pending.id == id else { throw WUSTLoginClientError.verificationNotPending }
        let expectedVersion = version
        if method == .otp { throw AuthServerReAuthError.methodNotSupported(.otp) }
        let sending = try await AuthServerReAuthService().send(method, for: pending.challenge, using: pending.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        guard var held = pendingReAuth, held.id == id else { throw WUSTLoginClientError.verificationNotPending }
        held.lastSending = sending
        // The server has switched methods for the send (also on cooldown: a code already exists
        // and must be submitted with that method's `reAuthType`).
        if held.challenge.currentMethod != method {
            var hint: String? = nil
            if case .sent(let receipt) = sending { hint = receipt.maskedMobile }
            held.challenge = Self.asMethod(held.challenge, method: method, hint: hint)
        }
        pendingReAuth = held
        return .loginRequired
    }

    private static func asMethod(_ challenge: AuthServerReAuthChallenge, method: AuthServerReAuthMethod,
                                 hint: String?) -> AuthServerReAuthChallenge {
        AuthServerReAuthChallenge(service: challenge.service, isMultifactor: challenge.isMultifactor,
            availableMethods: challenge.availableMethods, currentMethod: method,
            accountHint: hint ?? challenge.accountHint, reason: challenge.reason, userID: challenge.userID)
    }

    /// Submits the SMS code. Wrong code throws `AuthServerReAuthError.rejected(.invalidCode)` and
    /// the challenge stays pending for a retry; success continues the original login (CAS
    /// follow-up, business session, account check) and returns `.authenticated`.
    public func submitReAuthCode(_ code: String) async throws -> WUSTLoginResult {
        try await run(kind: .login, cancelOnCallerCancellation: true) { try await self.performSubmitReAuth(code: code) }
    }

    private func performSubmitReAuth(code: String) async throws -> WUSTLoginResult {
        guard let pending = pendingReAuth else { throw WUSTLoginClientError.verificationNotPending }
        let id = pending.id
        let expectedVersion = version
        let outcome: AuthServerReAuthOutcome
        do {
            outcome = try await AuthServerReAuthService().submit(code, for: pending.challenge, using: pending.session, sessionDiagnostics: sessionDiagnostics)
        } catch AuthServerReAuthError.rejected(.invalidCode) {
            try checkActive(expectedVersion)
            // Wrong code: same challenge stays pending so the App can retry.
            guard pendingReAuth?.id == id else { throw WUSTLoginClientError.verificationNotPending }
            throw AuthServerReAuthError.rejected(.invalidCode)
        } catch let failure as AuthServerReAuthError {
            // `.unauthorized` / `.challengeExpired`: the server forgot the challenge.
            // Drop it; the App must restart login.
            if pendingReAuth?.id == id { clearPendingReAuth() }
            throw failure
        }
        try checkActive(expectedVersion)
        // Must still be the same pending challenge before and after business validation.
        guard pendingReAuth?.id == id else { throw WUSTLoginClientError.verificationNotPending }
        switch outcome {
        case .rejected:
            throw AuthServerReAuthError.rejected(.invalidCode)
        case .verified:
            return try await completeSchoolLogin(using: pending.session, requiringPendingReAuthID: id)
        }
    }

    /// Abandons the pending secondary verification and discards its session. Any in-flight
    /// send/submit for it is cancelled and cannot revive the login afterwards.
    public func cancelReAuthLogin() async {
        guard pendingReAuth != nil else { return }
        version += 1
        clearPendingReAuth()
        let task = operation?.task
        operation = nil
        task?.cancel()
        if let task { _ = await task.result }
    }

    private func clearPendingReAuth() {
        pendingReAuth?.session.invalidateAndCancel()
        pendingReAuth = nil
    }

    public func sendLoginSMSCode(
        to account: String, maxSliderAttempts: Int = 3,
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil
    ) async throws -> Int? {
        _ = try await run(kind: .login) {
            try await self.performSendLoginSMS(account: account, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics)
        }
        return pendingSMSLogin?.context.resendAfterSeconds
    }

    public func loginWithSMSCode(_ code: String) async throws -> WUSTLoginResult {
        try await run(kind: .login) {
            try await self.performSMSLogin(code: code)
        }
    }

    private func performSendLoginSMS(
        account: String, maxSliderAttempts: Int,
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?
    ) async throws -> WUSTLoginResult {
        clearPendingManualLogin()
        clearPendingPasswordPreparation()
        clearPendingSMSLogin()
        clearPendingReAuth()
        let expectedVersion = version
        let candidate = Self.makeSession(configuration: configuration)
        var prepared = false
        defer { if !prepared { candidate.invalidateAndCancel() } }
        let context = try await AuthServerSMSLoginService().sendCode(
            account: account, using: candidate, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics
        )
        try checkActive(expectedVersion)
        pendingSMSLogin = (context, candidate)
        prepared = true
        return .loginRequired
    }

    private func performSMSLogin(code: String) async throws -> WUSTLoginResult {
        guard let pendingSMSLogin else { throw WUSTLoginClientError.verificationNotPending }
        let expectedVersion = version
        let result = try await AuthServerSMSLoginService().login(code: code, context: pendingSMSLogin.context, using: pendingSMSLogin.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        if case .loginNotCompleted(let refreshed) = result {
            self.pendingSMSLogin = (refreshed, pendingSMSLogin.session)
            throw AuthServerLoginError.loginNotCompleted
        }
        return try await completeSchoolLogin(using: pendingSMSLogin.session)
    }

    private func clearPendingSMSLogin() {
        pendingSMSLogin?.session.invalidateAndCancel()
        pendingSMSLogin = nil
    }

    private func clearPendingManualLogin() {
        pendingManualLogin?.cancel()
        pendingManualLogin = nil
    }

    private func clearPendingPasswordPreparation() {
        pendingPasswordPreparation?.task.cancel()
        pendingPasswordPreparation?.session.invalidateAndCancel()
        pendingPasswordPreparation = nil
    }

    func adoptUndergraduateWebSession(_ cookies: [HTTPCookie]) async throws -> WUSTLoginResult {
        try await run(kind: .login) { try await self.validateUndergraduateWebSession(cookies) }
    }

    private func completeSchoolLogin(
        using authenticatedSession: URLSession,
        requiringPendingReAuthID requiredID: UUID? = nil
    ) async throws -> WUSTLoginResult {
        let cookies = authenticatedSession.configuration.httpCookieStorage?.cookies ?? []
        return try await validateUndergraduateWebSession(cookies, requiringPendingReAuthID: requiredID)
    }

    private func validateUndergraduateWebSession(_ cookies: [HTTPCookie],
                                                 requiringPendingReAuthID requiredID: UUID? = nil) async throws -> WUSTLoginResult {
        let expectedVersion = version
        let candidate = Self.makeSession(configuration: configuration)
        var accepted = false
        defer { if !accepted { candidate.invalidateAndCancel() } }
        let auth = UndergraduateAuthService()
        try auth.importSessionCookies(cookies, into: candidate, diagnostics: sessionDiagnostics)
        let result: WUSTLoginResult
        do {
            try auth.requireImportedTeachingCookie(cookies, in: candidate, diagnostics: sessionDiagnostics)
            result = .authenticated(cookie: try await validateTeachingSession(using: candidate, expectedVersion: expectedVersion))
        } catch where Self.canDeferTeachingSession(error) && Self.hasSchoolCookies(in: candidate) {
            try checkActive(expectedVersion)
            // Confirm SSO independently. A teaching error or a Cookie alone cannot prove sign-in.
            do { _ = try await PersonalCenterService().fetchNickname(using: candidate) }
            catch PersonalCenterError.authenticationRequired {
                try checkActive(expectedVersion)
                throw WUSTLoginClientError.notAuthenticated
            }
            result = .schoolAuthenticated
        }
        try checkActive(expectedVersion)
        // A cancelled or replaced challenge must not adopt a session it started.
        if let requiredID, pendingReAuth?.id != requiredID { throw CancellationError() }

        version += 1
        clearPendingManualLogin()
        clearPendingPasswordPreparation()
        clearPendingSMSLogin()
        clearPendingReAuth()
        session.invalidateAndCancel()
        session = candidate
        accepted = true
        sessionInvalidated = false
        if case .schoolAuthenticated = result { signInState = .schoolOnly }
        else { signInState = .teachingReady }
        return result
    }

    private func validateTeachingSession(using session: URLSession, expectedVersion: Int) async throws -> String {
        let cookie = try await UndergraduateAuthService().currentSessionCookie(using: session, diagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        _ = try await StudentInfoService().fetchStudentInfo(cookie: cookie, using: session, diagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        return cookie
    }

    private static func hasSchoolCookies(in session: URLSession) -> Bool {
        let login = URL(string: "https://auth.wust.edu.cn/authserver/login")!
        let personalCenter = URL(string: "https://auth.wust.edu.cn/personalInfo/personalMobile/index.html")!
        let storage = session.configuration.httpCookieStorage
        return [login, personalCenter].contains { storage?.cookies(for: $0)?.isEmpty == false }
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

    private static func canDeferTeachingSession(_ error: any Error) -> Bool {
        switch error {
        case UndergraduateAuthServiceError.teachingCookieNotReceived,
             UndergraduateAuthServiceError.teachingCookieScopeMismatch,
             UndergraduateAuthServiceError.cookieMissing,
             UndergraduateAuthServiceError.cookieLostDuringValidation,
             UndergraduateAuthServiceError.sessionRedirected,
             UndergraduateAuthServiceError.invalidSession,
             AuthServerLoginError.teachingSessionNotEstablished:
            return true
        default:
            return isTeachingOutage(error)
        }
    }


    public func fetchStudentInfo() async throws -> StudentInfo {
        let expectedVersion = version
        let diagnostics = sessionDiagnostics
        let info = try await withUndergraduateSession { cookie, session in
            try await StudentInfoService().fetchStudentInfo(cookie: cookie, using: session, diagnostics: diagnostics)
        }
        try checkActive(expectedVersion)
        return info
    }

    public func fetchStudentInfo(includeAvatar: Bool) async throws -> StudentInfo {
        let expectedVersion = version
        var info = try await fetchStudentInfo()
        if includeAvatar { info.avatarData = try await fetchStudentAvatar() }
        try checkActive(expectedVersion)
        return info
    }

    public func fetchStudentAvatar() async throws -> Data? {
        try await withPersonalSession { session in
            try await StudentAvatarService().fetchAvatar(using: session)
        }
    }

    public func withUndergraduateSession<Value: Sendable>(
        authenticationFailure: @Sendable (any Error) -> Bool = { _ in false },
        perform request: @Sendable (String, URLSession) async throws -> Value
    ) async throws -> Value {
        let expectedVersion = version
        let cookie: String
        switch try await ensureSession() {
        case .authenticated(let value): cookie = value
        case .schoolAuthenticated: throw WUSTLoginClientError.teachingSessionUnavailable
        case .loginRequired: throw WUSTLoginClientError.notAuthenticated
        }
        try checkActive(expectedVersion)
        do {
            let value = try await request(cookie, session)
            try checkActive(expectedVersion)
            return value
        } catch {
            try checkActive(expectedVersion)
            if authenticationFailure(error) {
                sessionInvalidated = true
                throw WUSTLoginClientError.notAuthenticated
            }
            throw error
        }
    }

    func withPersonalSession<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        try await withSchoolSession(perform: request)
    }

    /// Uses a previously confirmed school session without probing teaching availability.
    /// Suitable for school-cookie snapshots and independent personal-center services.
    /// The request must validate its own site's response; this is not a session refresh.
    public func withSchoolSession<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        guard signInState != .signedOut else { throw WUSTLoginClientError.notAuthenticated }
        return try await withSiteSession(perform: request)
    }

    // Each site validates its own session and can use the shared SSO cookies.
    func withSiteSession<Value: Sendable>(
        perform request: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        let expectedVersion = version
        try checkActive(expectedVersion)
        do {
            let value = try await request(session)
            try checkActive(expectedVersion)
            return value
        } catch {
            try checkActive(expectedVersion)
            throw error
        }
    }

    /// Creates a native personal-center registration flow from the authenticated client.
    /// The returned object copies cookies, retains this client's transport lifetime, and
    /// becomes unusable after logout or adoption of a different session generation.
    public func makePasskeyRegistration(deviceName: String = PasskeyApplicationIdentity.defaultApplicationName,
                                         applicationName: String? = nil) async throws -> AuthServerPasskeyRegistration {
        try await makePasskeyFlow(deviceName: deviceName, applicationName: applicationName, allowsRegistration: true)
    }

    /// A removal-only flow: attempting registration on it fails before any school request.
    public func makePasskeyRemoval(applicationName: String? = nil) async throws -> AuthServerPasskeyRegistration {
        let name = (applicationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return try await makePasskeyFlow(deviceName: name.isEmpty ? PasskeyApplicationIdentity.defaultApplicationName : name,
                                  applicationName: applicationName, allowsRegistration: false)
    }

    private func makePasskeyFlow(deviceName: String, applicationName: String?, allowsRegistration: Bool) async throws -> AuthServerPasskeyRegistration {
        let expectedVersion = version
        guard signInState != .signedOut else { throw WUSTLoginClientError.notAuthenticated }
        try checkActive(expectedVersion)
        let copy = (session.configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        copy.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        copy.urlCache = nil
        for cookie in session.configuration.httpCookieStorage?.cookies ?? [] {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domain == "auth.wust.edu.cn" || domain == "wust.edu.cn" { copy.httpCookieStorage?.setCookie(cookie) }
        }
        let candidate = URLSession(configuration: copy)
        do {
            return try AuthServerPasskeyRegistration(deviceName: deviceName, applicationName: applicationName, allowsRegistration: allowsRegistration, session: candidate,
                validateOwner: { try await self.checkActive(expectedVersion) },
                otpCode: { date in
                    try await self.passkeyRegistrationOTP(at: date, expectedVersion: expectedVersion)
                })
        } catch {
            candidate.invalidateAndCancel()
            throw error
        }
    }

    private func passkeyRegistrationOTP(at date: Date, expectedVersion: Int) throws -> String? {
        try checkActive(expectedVersion)
        guard let secret = try otpSecretStore.load(account: username, host: Self.otpHost),
              secret.parameters.digits == 6 else { return nil }
        return try secret.code(at: date)
    }

    public func logout() async throws {
        guard !loggingOut else { throw WUSTLoginClientError.operationInProgress }
        loggingOut = true
        defer { loggingOut = false }
        version += 1
        clearPendingManualLogin()
        clearPendingPasswordPreparation()
        clearPendingSMSLogin()
        clearPendingReAuth()
        let task = operation?.task
        operation = nil
        task?.cancel()
        session.invalidateAndCancel()
        session = Self.makeSession(configuration: configuration)
        sessionInvalidated = false
        signInState = .signedOut
        if let task { _ = await task.result }
    }

    private func run(
        kind: OperationKind,
        cancelOnCallerCancellation: Bool = false,
        body: @escaping @Sendable () async throws -> WUSTLoginResult
    ) async throws -> WUSTLoginResult {
        guard !loggingOut else { throw WUSTLoginClientError.operationInProgress }
        if let active = operation {
            guard kind == .check && active.kind == .check else {
                throw WUSTLoginClientError.operationInProgress
            }
            return try await active.task.value
        }
        let id = UUID()
        let task = Task { try await body() }
        operation = (id, kind, task)
        defer { if operation?.id == id { operation = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            if cancelOnCallerCancellation { task.cancel() }
        }
    }

    private func checkSession() async throws -> WUSTLoginResult {
        let expectedVersion = version
        if signInState == .schoolOnly {
            return try await retryTeachingSession(expectedVersion: expectedVersion, requiresCAS: sessionInvalidated)
        }
        if sessionInvalidated {
            return try await recoverExpiredTeachingSession(expectedVersion: expectedVersion)
        }
        do {
            let cookie = try await UndergraduateAuthService().currentSessionCookie(using: session, diagnostics: sessionDiagnostics)
            try checkActive(expectedVersion)
            return .authenticated(cookie: cookie)
        } catch where Self.isTeachingOutage(error) && Self.hasSchoolCookies(in: session) {
            let teachingError = error
            try checkActive(expectedVersion)
            do { _ = try await PersonalCenterService().fetchNickname(using: session) }
            catch PersonalCenterError.authenticationRequired {
                try checkActive(expectedVersion)
                throw teachingError
            }
            try checkActive(expectedVersion)
            signInState = .schoolOnly
            return .schoolAuthenticated
        } catch UndergraduateAuthServiceError.cookieMissing,
                UndergraduateAuthServiceError.cookieLostDuringValidation,
                UndergraduateAuthServiceError.sessionRedirected,
                UndergraduateAuthServiceError.invalidSession {
            return try await recoverExpiredTeachingSession(expectedVersion: expectedVersion)
        }
    }

    private func recoverExpiredTeachingSession(expectedVersion: Int) async throws -> WUSTLoginResult {
        try checkActive(expectedVersion)
        sessionInvalidated = true
        guard signInState == .teachingReady, Self.hasSchoolCookies(in: session) else {
            return .loginRequired
        }
        return try await retryTeachingSession(expectedVersion: expectedVersion, requiresCAS: true)
    }

    private func retryTeachingSession(expectedVersion: Int, requiresCAS: Bool = false) async throws -> WUSTLoginResult {
        let current = session
        do {
            if !requiresCAS {
                do {
                    let cookie = try await validateTeachingSession(using: current, expectedVersion: expectedVersion)
                    signInState = .teachingReady
                    sessionInvalidated = false
                    return .authenticated(cookie: cookie)
                } catch UndergraduateAuthServiceError.cookieMissing,
                        UndergraduateAuthServiceError.cookieLostDuringValidation,
                        UndergraduateAuthServiceError.sessionRedirected,
                        UndergraduateAuthServiceError.invalidSession {
                    try checkActive(expectedVersion)
                }
            }
            try await UndergraduateAuthService().establishSession(using: current)
            try checkActive(expectedVersion)
            let cookie = try await validateTeachingSession(using: current, expectedVersion: expectedVersion)
            signInState = .teachingReady
            sessionInvalidated = false
            return .authenticated(cookie: cookie)
        } catch where Self.canDeferTeachingSession(error) {
            try checkActive(expectedVersion)
            do { _ = try await PersonalCenterService().fetchNickname(using: current) }
            catch PersonalCenterError.authenticationRequired {
                try checkActive(expectedVersion)
                signInState = .signedOut
                sessionInvalidated = true
                return .loginRequired
            }
            try checkActive(expectedVersion)
            signInState = .schoolOnly
            return .schoolAuthenticated
        }
    }

    // MARK: - OTP (security token) secondary verification
    //
    // Every network step below runs through `run(kind: .login)`, the same operation gate the
    // password/SMS paths use, so concurrent OTP steps (or a login/logout in between) are mutually
    // exclusive. Each step also re-checks the pending challenge id and generation after every await.
    // The actor's isolation alone is *not* relied on for mutual exclusion.

    public enum OTPStatus: Sendable, Equatable {
        /// No confirmed secret for this account on this client.
        case notConfigured
        case configured(issuer: String?, accountLabel: String?)
    }

    /// Whether a *confirmed* OTP secret is stored for this account. This says nothing about
    /// the school's own binding state (see `pendingOTPBinding`).
    public func otpStatus() -> OTPStatus {
        let secret = try? otpSecretStore.load(account: username, host: Self.otpHost)
        guard let secret else { return .notConfigured }
        return .configured(issuer: secret.issuer, accountLabel: secret.accountLabel)
    }

    /// Removes the stored OTP secret. Distinct from `logout()`: session cookies are untouched.
    public func deleteOTPSecret() throws {
        try otpSecretStore.delete(account: username, host: Self.otpHost)
    }

    /// Server-side OTP binding state of the pending challenge, if already known.
    /// `clockOffset` is nil when the server clock could not be read (local clock in use).
    public var pendingOTPBinding: AuthServerReAuthService.OTPBindingState? { pendingReAuth?.otpBinding }

    /// Selects OTP as the method for the pending challenge (no code is sent). Learns the binding
    /// verification channels (masked phone/e-mail) and the server clock offset. Fails if OTP is not offered.
    public func selectOTPMethod() async throws -> AuthServerReAuthService.OTPBindingState? {
        guard let id = pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        let result = ResultBox<AuthServerReAuthService.OTPBindingState?>()
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) {
            result.set(try await self.performSelectOTP(id: id))
            return .loginRequired
        }
        return result.value ?? nil
    }

    /// Internal, non-gated body used by the automatic OTP path (already inside `run`).
    private func performSelectOTP(id: UUID) async throws -> AuthServerReAuthService.OTPBindingState? {
        guard var held = pendingReAuth, held.id == id else { throw WUSTLoginClientError.verificationNotPending }
        let expectedVersion = version
        guard held.challenge.availableMethods.contains(.otp) else { throw AuthServerReAuthError.methodUnavailable(.otp) }
        let switched = try await AuthServerReAuthService().switchMethodDetailed(.otp, for: held.challenge, using: held.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        // The server clock the page itself uses comes from POST /authserver/systemTime (public
        // reAuth.js). If it cannot be read, the binding's `systemTime` is used if present; otherwise
        // the local clock is used and `clockOffset` is nil (the App must not claim it was synced).
        let binding: AuthServerReAuthService.OTPBindingState?
        if let clock = try? await AuthServerReAuthService().fetchServerTime(for: held.challenge, using: held.session) {
            binding = AuthServerReAuthService.OTPBindingState(
                maskedPhone: switched.otpBinding?.maskedPhone, maskedEmail: switched.otpBinding?.maskedEmail,
                serverTime: clock.serverTime, receivedAt: clock.receivedAt)
        } else {
            try checkActive(expectedVersion)
            binding = switched.otpBinding
        }
        try checkActive(expectedVersion)
        guard var current = pendingReAuth, current.id == id else { throw WUSTLoginClientError.verificationNotPending }
        current.otpBinding = binding
        current.challenge = Self.asMethod(current.challenge, method: .otp, hint: nil)
        pendingReAuth = current
        return switched.otpBinding
    }

    /// OTP binding channels the page offers (phone is the default when both exist). Requires
    /// `selectOTPMethod()` first.
    public func otpBindingOptions() -> AuthServerReAuthService.OTPBindingOptions? {
        guard let binding = pendingReAuth?.otpBinding else { return nil }
        return AuthServerReAuthService.OTPBindingOptions(phoneAvailable: binding.maskedPhone != nil,
            emailAvailable: binding.maskedEmail != nil, maskedPhone: binding.maskedPhone, maskedEmail: binding.maskedEmail)
    }

    /// Step 1 of binding/recovery: sends a verification code to the user's phone or e-mail.
    /// Only after the user explicitly confirmed the send.
    public func sendOTPBindingCode(channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> AuthServerReAuthService.OTPBindingCodeReceipt {
        guard let id = pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        let receipt = ResultBox<AuthServerReAuthService.OTPBindingCodeReceipt>()
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) {
            receipt.set(try await self.performSendOTPBinding(id: id, channel: channel))
            return .loginRequired
        }
        guard let value = receipt.value else { throw WUSTLoginClientError.verificationNotPending }
        return value
    }

    private func performSendOTPBinding(id: UUID, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> AuthServerReAuthService.OTPBindingCodeReceipt {
        guard let pending = pendingReAuth, pending.id == id, pending.challenge.currentMethod == .otp else { throw WUSTLoginClientError.verificationNotPending }
        let expectedVersion = version
        let receipt = try await AuthServerReAuthService().sendOTPBindingCode(channel: channel, for: pending.challenge, using: pending.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        guard pendingReAuth?.id == id else { throw WUSTLoginClientError.verificationNotPending }
        return receipt
    }

    /// Step 2 + 3: validates the binding code and returns the raw QR image the school issues
    /// (`data:image/jpeg;base64,…` bytes). Treat as sensitive; show it to the user so the token
    /// app can scan it. The secret is not stored here. Cancellation between the school's
    /// verification and QR issuance aborts before the QR is requested.
    public func fetchOTPBindingQRCode(code: String, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> Data {
        guard let id = pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        let image = ResultBox<Data>()
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) {
            image.set(try await self.performFetchOTPBindingQR(id: id, code: code, channel: channel))
            return .loginRequired
        }
        guard let value = image.value else { throw WUSTLoginClientError.verificationNotPending }
        return value
    }

    private func performFetchOTPBindingQR(id: UUID, code: String, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> Data {
        guard let pending = pendingReAuth, pending.id == id, pending.challenge.currentMethod == .otp else { throw WUSTLoginClientError.verificationNotPending }
        let expectedVersion = version
        // Between the school's code check and QR issuance this closure runs: logout/cancel
        // cancel the gated task, so cancellation here means "do not issue the QR".
        let image = try await AuthServerReAuthService().fetchOTPBindingQRCode(code: code, channel: channel, for: pending.challenge,
            using: pending.session, sessionDiagnostics: sessionDiagnostics) { try Task.checkCancellation() }
        try checkActive(expectedVersion)
        guard pendingReAuth?.id == id else { throw WUSTLoginClientError.verificationNotPending }
        return image
    }

    public enum OTPImportSource: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        /// A standard `otpauth://` URI pasted by the user (or a school QR link in that format).
        case uri(String)
        /// QR image data (JPEG/PNG bytes or a `data:` URL) to decode.
        case qrImage(Data)

        public var description: String {
            switch self {
            case .uri: "OTPImportSource.uri(<redacted>)"
            case .qrImage(let data): "OTPImportSource.qrImage(\(data.count) bytes)"
            }
        }
        public var debugDescription: String { description }
    }

    /// Imports a candidate secret **into memory only** for the pending challenge. It becomes
    /// usable only after `confirmOTPImport(code:)` succeeded locally and at the school.
    /// The school's token is six digits; a secret with a different digit count is rejected here
    /// rather than at the first HTTP submission.
    public func importOTP(_ source: OTPImportSource) async throws -> OTPSecret {
        guard var held = pendingReAuth else { throw WUSTLoginClientError.verificationNotPending }
        let secret: OTPSecret
        switch source {
        case .uri(let text): secret = try OTPURIImporter.parse(text)
        case .qrImage(let data): secret = try OTPQRCodeImporter.importSecret(fromImageData: data)
        }
        guard secret.parameters.digits == 6 else { throw OTPConfirmationError.unsupportedDigits(secret.parameters.digits) }
        held.importedOTP = secret
        pendingReAuth = held
        return secret
    }

    public enum OTPConfirmationError: Error, Sendable, Equatable, LocalizedError {
        /// The user's code did not match what this secret generates for the current step ±1.
        case localMismatch
        /// The school's OTP submission only accepts six digits.
        case unsupportedDigits(Int)
        public var errorDescription: String? {
            switch self {
            case .localMismatch: "输入的动态口令与导入的令牌不一致，请确认验证器已保存同一条目、手机时间准确后重试。"
            case .unsupportedDigits(let digits): "学校只接受 6 位动态口令，该令牌为 \(digits) 位，无法导入。"
            }
        }
    }

    /// Confirms an imported secret with the user's six-digit code. Order: (1) regenerate for the
    /// current step ±1 using the *same* server-offset-corrected clock and require a local match;
    /// (2) generate for the corrected "now" and submit that to the school. Only when the school
    /// accepts is the secret persisted. Any failure leaves the store untouched.
    public func confirmOTPImport(code: String) async throws -> WUSTLoginResult {
        guard let id = pendingReAuth?.id, let candidate = pendingReAuth?.importedOTP else {
            throw WUSTLoginClientError.verificationNotPending
        }
        guard candidate.parameters.digits == 6 else { throw OTPConfirmationError.unsupportedDigits(candidate.parameters.digits) }
        let reference = otpReferenceDate()
        guard Self.otpCode(code, matches: candidate, at: reference) else { throw OTPConfirmationError.localMismatch }
        return try await run(kind: .login, cancelOnCallerCancellation: true) {
            try await self.performOTPSubmit(id: id, secret: candidate, persistOnSuccess: true)
        }
    }

    /// Verifies with the stored OTP secret. Bounded attempts; on mismatch the secret is kept
    /// and the caller may fall back to SMS/WeCom.
    public func submitReAuthOTPCode() async throws -> WUSTLoginResult {
        guard let id = pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        guard let secret = try otpSecretStore.load(account: username, host: Self.otpHost) else {
            throw OTPNotConfiguredError()
        }
        return try await run(kind: .login, cancelOnCallerCancellation: true) {
            try await self.performOTPSubmit(id: id, secret: secret, persistOnSuccess: false)
        }
    }

    public struct OTPNotConfiguredError: Error, Sendable, Equatable, LocalizedError {
        public init() {}
        public var errorDescription: String? { "尚未配置 OTP 安全令牌，请先绑定或导入。" }
    }

    public enum OTPVerificationError: Error, Sendable, Equatable, LocalizedError {
        /// Bounded attempts exhausted for this challenge; fall back to another method.
        case attemptsExhausted
        /// Rejected by the school. Secret kept.
        case rejectedByServer

        public var errorDescription: String? {
            switch self {
            case .attemptsExhausted: "动态口令多次未通过，请检查验证器时间后重试，或改用短信验证。"
            case .rejectedByServer: "学校未接受此动态口令，请检查验证器或改用短信验证。"
            }
        }
    }

    private static let maxOTPAttempts = 3

    /// "Now" corrected by the server clock offset learned from `systemTime`, when available.
    /// Both the local confirmation and the submitted code use this same reference.
    private func otpReferenceDate(now: Date = Date()) -> Date {
        now.addingTimeInterval(pendingReAuth?.otpBinding?.clockOffset ?? 0)
    }

    private func performOTPSubmit(id: UUID, secret: OTPSecret, persistOnSuccess: Bool, stepOffset: Int = 0) async throws -> WUSTLoginResult {
        guard var held = pendingReAuth, held.id == id else { throw WUSTLoginClientError.verificationNotPending }
        guard held.challenge.currentMethod == .otp else { throw AuthServerReAuthError.methodNotSupported(held.challenge.currentMethod) }
        guard held.otpAttempts < Self.maxOTPAttempts else { throw OTPVerificationError.attemptsExhausted }
        held.otpAttempts += 1
        pendingReAuth = held
        let expectedVersion = version
        let code = try secret.code(at: otpReferenceDate().addingTimeInterval(TimeInterval(stepOffset) * secret.parameters.period))
        let outcome: AuthServerReAuthOutcome
        do {
            outcome = try await AuthServerReAuthService().submit(code, for: held.challenge, using: held.session, sessionDiagnostics: sessionDiagnostics)
        } catch let error as AuthServerReAuthError {
            if pendingReAuth?.id == id, case .rejected(.unauthorized) = error { clearPendingReAuth() }
            throw error
        }
        try checkActive(expectedVersion)
        guard var current = pendingReAuth, current.id == id else { throw WUSTLoginClientError.verificationNotPending }
        switch outcome {
        case .rejected:
            if current.otpAttempts >= Self.maxOTPAttempts { throw OTPVerificationError.attemptsExhausted }
            throw OTPVerificationError.rejectedByServer
        case .verified:
            if persistOnSuccess { try otpSecretStore.save(secret, account: username, host: Self.otpHost) }
            current.importedOTP = nil
            pendingReAuth = current
            return try await completeSchoolLogin(using: current.session, requiringPendingReAuthID: id)
        }
    }

    /// Confirms a user-entered code against a candidate secret locally (±1 time step for clock
    /// skew, on top of the server offset already applied to `date`).
    public static func otpCode(_ code: String, matches secret: OTPSecret, at date: Date) -> Bool {
        guard code.count == secret.parameters.digits else { return false }
        for step in -1...1 {
            if let generated = try? secret.code(at: date.addingTimeInterval(TimeInterval(step) * secret.parameters.period)),
               generated == code { return true }
        }
        return false
    }


    private func checkActive(_ expectedVersion: Int) throws {
        try Task.checkCancellation()
        guard version == expectedVersion, !loggingOut else { throw CancellationError() }
    }

    private nonisolated static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
        let copy = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        copy.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        copy.urlCache = nil
        return URLSession(configuration: copy)
    }
}
