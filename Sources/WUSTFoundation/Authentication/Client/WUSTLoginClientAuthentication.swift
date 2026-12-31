import Foundation

// Client-owned state for login attempts, including the transport needed for second-factor verification.
struct AuthenticationCoordinator {
    var pendingSMSLogin: (context: AuthServerSMSLoginContext, session: URLSession)?
    var pendingReAuth: PendingReAuth?
    var automaticReAuthFailure: AutomaticReAuthFailure?
    var pendingPasswordPreparation: PasswordPreparation?
    var pendingManualLogin: ManualSliderCaptchaSession?

    /// Keep the originating service and challenge, never a closure that can resubmit credentials.
    struct PendingReAuth {
        let diagnosticID = ParsingDiagnostics.trace?.id ?? UUID()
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
        var destination: SchoolLoginDestination = .teaching
        var loginUserAgent: String = AuthServerRequestHeaders.userAgent
    }

    struct PasswordPreparation: Sendable {
        let id: UUID
        let session: URLSession
        let task: Task<AuthServerLoginPreparation, Error>
    }

    mutating func clearPendingReAuth() {
        pendingReAuth?.session.invalidateAndCancel()
        pendingReAuth = nil
        automaticReAuthFailure = nil
    }

    mutating func clearPendingSMSLogin() {
        pendingSMSLogin?.session.invalidateAndCancel()
        pendingSMSLogin = nil
    }

    mutating func clearPendingManualLogin() {
        pendingManualLogin?.cancel()
        pendingManualLogin = nil
    }

    mutating func clearPendingPasswordPreparation() {
        pendingPasswordPreparation?.task.cancel()
        pendingPasswordPreparation?.session.invalidateAndCancel()
        pendingPasswordPreparation = nil
    }

    mutating func cancelAll() {
        clearPendingManualLogin()
        clearPendingPasswordPreparation()
        clearPendingSMSLogin()
        clearPendingReAuth()
    }
}

/// Safe metadata describing why automatic secondary verification stopped.
/// Contains no account identifiers, secrets, verification codes or response bodies.
public struct AutomaticReAuthFailure: Sendable, Equatable, LocalizedError {
    /// 登录流程中产生本条诊断的步骤。
    public enum Stage: String, Sendable {
        /// 当前挑战未提供动态口令验证。
        case otpNotOffered
        /// 本机尚未保存动态口令密钥。
        case secretMissing
        /// 读取本机动态口令密钥。
        case secretRead
        /// 选择额外验证方式。
        case selectMethod
        /// 提交动态口令。
        case submitOTP
        /// 完成认证后的登录流程。
        case completeLogin
        /// 自动生成的动态码未通过校验。
        case rejected
    }

    /// 当前操作所处的阶段。
    public let stage: Stage
    /// 失败类型，不包含原始响应。
    public let errorType: String?
    /// 失败时返回的业务错误码。
    public let errorCode: Int?
    /// 本次失败的具体原因。
    public let cause: String?

    init(stage: Stage, error: (any Error)? = nil) {
        self.stage = stage
        errorType = error.map { String(reflecting: type(of: $0)) }
        if let storeError = error as? OTPSecretStoreError, case .keychain(let status) = storeError {
            errorCode = Int(status)
        } else {
            errorCode = error.map { ($0 as NSError).code }
        }
        switch error {
        case let error as OTPSecretStoreError: cause = error.errorDescription
        case let error as AuthServerReAuthError: cause = error.errorDescription
        case let error as AuthServerLoginError: cause = error.errorDescription
        case let error as UndergraduateAuthServiceError: cause = error.errorDescription
        default: cause = nil
        }
    }

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        let detail: String
        switch stage {
        case .otpNotOffered: detail = "学校本次认证未提供 OTP 验证方式。"
        case .secretMissing: detail = "当前账号没有可读取的已保存 OTP 密钥。"
        case .secretRead: detail = "读取已保存的 OTP 密钥失败。"
        case .selectMethod: detail = "切换到学校 OTP 验证方式失败。"
        case .submitOTP: detail = "向学校提交自动生成的 OTP 时失败。"
        case .completeLogin: detail = "OTP 已通过，但认证回跳或登录会话校验失败。"
        case .rejected: detail = "学校未接受自动生成的 OTP，已达到自动尝试上限。"
        }
        let message = detail + (cause ?? "")
        guard let errorCode else { return message }
        return message + "错误码 " + String(errorCode) + "。"
    }
}

/// 本次校园登录完成后需要访问的目标服务。
public enum SchoolLoginDestination: Sendable {
    /// 教务服务。
    case teaching
    /// 校园班车。
    case campusShuttle
    /// 校园通知。
    case campusNotices
    /// 图书馆服务。
    case library
    /// 超星学习平台。
    case chaoxing
    /// 第二课堂。
    case secondClass
    /// 校园个人中心。
    case personalCenter

    var serviceURL: URL {
        switch self {
        case .teaching: URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
        case .library: LibraryAuthentication.serviceURL
        case .chaoxing: ChaoxingInbox.entry
        case .secondClass: SecondClassService.entryURL
        case .personalCenter: PersonalCenterService.page
        case .campusNotices: NoticeURL.campusCallback
        case .campusShuttle: URL(string: "https://portal.wust.edu.cn/shiro-cas")!
        }
    }
}

extension WUSTLoginClient {
    /// Fetches the form and prepares one trajectory without submitting a CAPTCHA or password.
    /// Start from the login view's task; loginWithAuthServer consumes the same session once.
    public func prepareAuthServerLogin(
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil
    ) async throws {
        do { return try await prepareAuthServerLoginCore(diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func prepareAuthServerLoginCore(
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil
    ) async throws {
        try requireIdleOperation()
        try Task.checkCancellation()
        authentication.clearPendingManualLogin()
        authentication.clearPendingReAuth()
        let expectedVersion = version
        let pending: AuthenticationCoordinator.PasswordPreparation
        if let existing = authentication.pendingPasswordPreparation { pending = existing }
        else {
            authentication.clearPendingSMSLogin()
            let candidate = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
            let task = Task { try await AuthServerLoginService().prepare(using: candidate, diagnostics: diagnostics) }
            pending = AuthenticationCoordinator.PasswordPreparation(id: UUID(), session: candidate, task: task)
            authentication.pendingPasswordPreparation = pending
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
            if authentication.pendingPasswordPreparation?.id == pending.id { authentication.clearPendingPasswordPreparation() }
            throw error
        }
    }

    /// Discards unused preparation when the login view closes or switches methods.
    public func cancelAuthServerLoginPreparation() {
        authentication.clearPendingPasswordPreparation()
    }

    /// Creates a user-operated CAPTCHA session. Its view loads the form/challenge without a password.
    public func prepareManualAuthServerLogin() throws -> ManualSliderCaptchaSession {
        do { return try prepareManualAuthServerLoginCore() }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func prepareManualAuthServerLoginCore() throws -> ManualSliderCaptchaSession {
        try requireIdleOperation()
        try Task.checkCancellation()
        authentication.clearPendingPasswordPreparation()
        authentication.clearPendingSMSLogin()
        authentication.clearPendingManualLogin()
        authentication.clearPendingReAuth()
        let value = ManualSliderCaptchaSession(using: Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier))
        authentication.pendingManualLogin = value
        return value
    }

    /// 丢弃当前手动滑块登录的待验证状态。
    public func cancelManualAuthServerLogin() { authentication.clearPendingManualLogin() }

    /// Continues the same session after ManualSliderCaptchaView reports server-confirmed success.
    public func loginWithManualAuthServer(password: String, verification: ManualSliderCaptchaSession) async throws -> WUSTLoginResult {
        do { return try await loginWithManualAuthServerCore(password: password, verification: verification) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func loginWithManualAuthServerCore(password: String, verification: ManualSliderCaptchaSession) async throws -> WUSTLoginResult {
        try await withTaskCancellationHandler {
            try await run(kind: .login, cancelOnCallerCancellation: true) {
                try await self.performManualAuthServerLogin(password: password, verification: verification)
            }
        } onCancel: { verification.cancel() }
    }

    private func performManualAuthServerLogin(password: String, verification: ManualSliderCaptchaSession) async throws -> WUSTLoginResult {
        guard !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        guard authentication.pendingManualLogin?.id == verification.id else { throw WUSTLoginClientError.staleVerification }
        authentication.clearPendingReAuth()
        let expectedVersion = version
        // Keep the reference until completion so logout/switching modes can invalidate it immediately.
        defer {
            if authentication.pendingManualLogin?.id == verification.id { authentication.pendingManualLogin = nil }
            verification.cancel()
        }
        let completion = try await verification.complete(username: username, password: password, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        switch completion.outcome {
        case .reAuthRequired(let challenge):
            // Re-auth needs the session alive; complete() hands it over instead of cancelling.
            guard let session = await verification.detachTransport() else { throw AuthServerLoginError.loginNotCompleted }
            // Cross-actor await: logout may have run meanwhile. Never revive a stale login.
            guard !Task.isCancelled, version == expectedVersion, !loggingOut, authentication.pendingManualLogin?.id == verification.id else {
                session.invalidateAndCancel()
                throw CancellationError()
            }
            return try await continueWithReAuth(challenge, using: session)
        case .completed:
            break
        }
        return try await validateUndergraduateWebSession(completion.cookies)
    }

    /// Password login. Throws a `WUSTFailure` with code `.codeRequired` when the server
    /// demands secondary verification; the client keeps that session so the App can call
    /// `sendReAuthSMSCode()` / `submitReAuthCode(_:)` on the same client. This is a distinct,
    /// expected step, not a password error.
    public func loginWithAuthServer(password: String, maxSliderAttempts: Int = 3,
                                    destination: SchoolLoginDestination = .teaching,
                                    diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> WUSTLoginResult {
        do { return try await loginWithAuthServerCore(password: password, maxSliderAttempts: maxSliderAttempts, destination: destination, diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func loginWithAuthServerCore(password: String, maxSliderAttempts: Int = 3,
                                    destination: SchoolLoginDestination = .teaching,
                                    diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws -> WUSTLoginResult {
        try await run(kind: .credential) {
            try await self.performAuthServerLogin(password: password, maxSliderAttempts: maxSliderAttempts, destination: destination, diagnostics: diagnostics)
        }
    }

    /// Signs in using an existing school passkey binding and a real WebAuthn authenticator.
    /// The authenticator owns the private key and obtains user verification; WF only exchanges
    /// the one-time assertion. Apple's associated-domain requirements still apply to the caller.
    public func loginWithPasskey(
        binding: AuthServerPasskeyBinding, applicationName: String? = nil,
        destination: SchoolLoginDestination = .teaching,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> WUSTLoginResult {
        do { return try await loginWithPasskeyCore(binding: binding, applicationName: applicationName, destination: destination, authenticate: authenticate) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func loginWithPasskeyCore(
        binding: AuthServerPasskeyBinding, applicationName: String? = nil,
        destination: SchoolLoginDestination = .teaching,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> WUSTLoginResult {
        try await run(kind: .credential, cancelOnCallerCancellation: true) {
            try await self.performPasskeyLogin(binding: binding, applicationName: applicationName, destination: destination, authenticate: authenticate)
        }
    }

    private func performPasskeyLogin(
        binding: AuthServerPasskeyBinding, applicationName: String?, destination: SchoolLoginDestination,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> WUSTLoginResult {
        authentication.clearPendingManualLogin()
        authentication.clearPendingSMSLogin()
        authentication.clearPendingReAuth()
        authentication.clearPendingPasswordPreparation()
        let expectedVersion = version
        let candidate = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
        var retained = false
        defer { if !retained { candidate.invalidateAndCancel() } }
        let identity = try PasskeyApplicationIdentity(applicationName: applicationName)
        let diagnostics = sessionDiagnostics
        let outcome = try await AuthServerPasskeyService().login(binding: binding, using: candidate,
            userAgent: identity.userAgent, service: destination.serviceURL, sessionDiagnostics: diagnostics,
            authenticate: authenticate)
        try checkActive(expectedVersion)
        retained = true
        return try await finishCredentialLogin(outcome, using: candidate, destination: destination,
                                               loginUserAgent: identity.userAgent)
    }

    private func performAuthServerLogin(password: String, maxSliderAttempts: Int, destination: SchoolLoginDestination,
                                        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> WUSTLoginResult {
        guard !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        guard (1...5).contains(maxSliderAttempts) else { throw SliderCaptchaError.invalidAttempts }
        authentication.clearPendingManualLogin()
        authentication.clearPendingSMSLogin()
        authentication.clearPendingReAuth()
        let expectedVersion = version
        if destination != .teaching { authentication.clearPendingPasswordPreparation() }
        let pending = authentication.pendingPasswordPreparation
        authentication.pendingPasswordPreparation = nil
        let candidate = pending?.session ?? Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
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
        else { preparation = try await service.prepare(service: destination.serviceURL, using: candidate, diagnostics: diagnostics) }
        try checkActive(expectedVersion)
        let outcome = try await service.login(username: username, password: password, preparation: preparation, using: candidate,
                                               maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        retained = true
        return try await finishCredentialLogin(outcome, using: candidate, destination: destination)
    }

    func finishCredentialLogin(_ outcome: AuthServerPasswordOutcome, using session: URLSession,
                               destination: SchoolLoginDestination,
                               loginUserAgent: String = AuthServerRequestHeaders.userAgent) async throws -> WUSTLoginResult {
        defer {
            if authentication.pendingReAuth?.session !== session { session.invalidateAndCancel() }
        }
        if case .reAuthRequired(let challenge) = outcome {
            return try await continueWithReAuth(challenge, using: session, destination: destination, loginUserAgent: loginUserAgent)
        }
        return try await completeSchoolLogin(using: session, destination: destination, loginUserAgent: loginUserAgent)
    }

    func continueWithReAuth(
        _ challenge: AuthServerReAuthChallenge,
        using session: URLSession,
        destination: SchoolLoginDestination = .teaching,
        loginUserAgent: String = AuthServerRequestHeaders.userAgent
    ) async throws -> WUSTLoginResult {
        let pending = AuthenticationCoordinator.PendingReAuth(id: UUID(), session: session, challenge: challenge,
                                                               destination: destination, loginUserAgent: loginUserAgent)
        authentication.pendingReAuth = pending
        authentication.automaticReAuthFailure = nil
        guard challenge.availableMethods.contains(.otp) else {
            authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .otpNotOffered)
            throw AuthServerLoginError.reAuthRequired(challenge)
        }
        let storedSecret: OTPSecret?
        do { storedSecret = try otp.load() }
        catch {
            authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .secretRead, error: error)
            throw error
        }
        guard let secret = storedSecret else {
            authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .secretMissing)
            throw AuthServerLoginError.reAuthRequired(challenge)
        }
        do { _ = try await performSelectOTP(id: pending.id) }
        catch {
            try Task.checkCancellation()
            authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .selectMethod, error: error)
            throw error
        }
        // The school's clock may differ from this device's. Submit the current step's code, then
        // the next and previous steps' codes, so a clock skew of up to one step still signs in.
        // At most `maxAutomaticOTPAttempts` submissions, about one second apart (two seconds in
        // total). Transport errors, cancellation and an expired challenge propagate unchanged.
        for (attempt, stepOffset) in Self.automaticOTPStepOffsets.enumerated() {
            if attempt > 0 { try await automaticOTPSleep(Self.automaticOTPRetryDelay) }
            try checkActive(version)
            guard authentication.pendingReAuth?.id == pending.id else { throw CancellationError() }
            do {
                return try await performOTPSubmit(id: pending.id, secret: secret, persistOnSuccess: false, stepOffset: stepOffset)
            } catch OTPVerificationError.rejectedByServer {
                continue
            } catch OTPVerificationError.attemptsExhausted {
                break
            } catch {
                try Task.checkCancellation()
                if authentication.automaticReAuthFailure == nil {
                    authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .submitOTP, error: error)
                }
                throw error
            }
        }
        authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .rejected)
        // The challenge stays pending: the App may show SMS / WeCom or a typed code.
        throw OTPVerificationError.rejectedByServer
    }

    private static let automaticOTPAttempts = 3
    private static let automaticOTPStepOffsets = [0, 1, -1]
    private static let automaticOTPRetryDelay: TimeInterval = 1

    /// 自动验证未能完成的原因，供选择后续验证方式。
    public var automaticReAuthFailure: AutomaticReAuthFailure? { authentication.automaticReAuthFailure }

    /// 当前登录流程待完成的额外验证。
    public var pendingReAuthChallenge: AuthServerReAuthChallenge? { authentication.pendingReAuth?.challenge }

    /// Requests one SMS for the pending challenge. Switches the server-side method to SMS first
    /// if the page opened on another method. A cooldown is reported, not treated as success.
    public func sendReAuthSMSCode() async throws -> AuthServerReAuthSMSSending {
        do { return try await sendReAuthSMSCodeCore() }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendReAuthSMSCodeCore() async throws -> AuthServerReAuthSMSSending {
        try await sendReAuthCode(method: .sms)
    }

    /// Requests one Enterprise WeChat code (`reAuthType=4`) for the pending challenge and
    /// switches the server-side method to it first when needed. Secondary verification only;
    /// the code still arrives in the WeCom app and is entered with `submitReAuthCode`.
    public func sendReAuthWeComCode() async throws -> AuthServerReAuthSMSSending {
        do { return try await sendReAuthWeComCodeCore() }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendReAuthWeComCodeCore() async throws -> AuthServerReAuthSMSSending {
        try await sendReAuthCode(method: .weCom)
    }

    private func sendReAuthCode(method: AuthServerReAuthMethod) async throws -> AuthServerReAuthSMSSending {
        guard let id = authentication.pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) { try await self.performSendReAuth(id: id, method: method) }
        guard let sending = authentication.pendingReAuth?.lastSending else { throw WUSTLoginClientError.verificationNotPending }
        return sending
    }

    private func performSendReAuth(id: UUID, method: AuthServerReAuthMethod) async throws -> WUSTLoginResult {
        guard let pending = authentication.pendingReAuth, pending.id == id else { throw WUSTLoginClientError.staleVerification }
        let expectedVersion = version
        if method == .otp { throw AuthServerReAuthError.methodNotSupported(.otp) }
        let sending = try await AuthServerReAuthService().send(method, for: pending.challenge, using: pending.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        guard var held = authentication.pendingReAuth, held.id == id else { throw WUSTLoginClientError.staleVerification }
        held.lastSending = sending
        // The server has switched methods for the send (also on cooldown: a code already exists
        // and must be submitted with that method's `reAuthType`).
        if held.challenge.currentMethod != method {
            var hint: String? = nil
            if case .sent(let receipt) = sending { hint = receipt.maskedMobile }
            held.challenge = Self.asMethod(held.challenge, method: method, hint: hint)
        }
        authentication.pendingReAuth = held
        return .loginRequired
    }

    static func asMethod(_ challenge: AuthServerReAuthChallenge, method: AuthServerReAuthMethod,
                                 hint: String?) -> AuthServerReAuthChallenge {
        AuthServerReAuthChallenge(service: challenge.service, isMultifactor: challenge.isMultifactor,
            availableMethods: challenge.availableMethods, currentMethod: method,
            accountHint: hint ?? challenge.accountHint, reason: challenge.reason, userID: challenge.userID)
    }

    /// Submits the SMS code. Wrong code throws `AuthServerReAuthError.rejected(.invalidCode)` and
    /// the challenge stays pending for a retry; success continues the original login (CAS
    /// follow-up, business session, account check) and returns `.authenticated`.
    public func submitReAuthCode(_ code: String, trustDevice: Bool = false) async throws -> WUSTLoginResult {
        do { return try await submitReAuthCodeCore(code, trustDevice: trustDevice) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    func submitReAuthCodeCore(_ code: String, trustDevice: Bool = false) async throws -> WUSTLoginResult {
        try await run(kind: .login, cancelOnCallerCancellation: true) { try await self.performSubmitReAuth(code: code, trustDevice: trustDevice) }
    }

    private func performSubmitReAuth(code: String, trustDevice: Bool) async throws -> WUSTLoginResult {
        guard let pending = authentication.pendingReAuth else { throw WUSTLoginClientError.verificationNotPending }
        let id = pending.id
        let expectedVersion = version
        let outcome: AuthServerReAuthOutcome
        do {
            outcome = try await AuthServerReAuthService().submitCore(code, for: pending.challenge, using: pending.session, trustDevice: trustDevice, sessionDiagnostics: sessionDiagnostics)
        } catch AuthServerReAuthError.rejected(.invalidCode) {
            try checkActive(expectedVersion)
            // Wrong code: same challenge stays pending so the App can retry.
            guard authentication.pendingReAuth?.id == id else { throw WUSTLoginClientError.staleVerification }
            throw AuthServerReAuthError.rejected(.invalidCode)
        } catch let failure as AuthServerReAuthError {
            // `.unauthorized` / `.challengeExpired`: the server forgot the challenge.
            // Drop it; the App must restart login.
            if authentication.pendingReAuth?.id == id { authentication.clearPendingReAuth() }
            throw failure
        }
        try checkActive(expectedVersion)
        // Must still be the same pending challenge before and after business validation.
        guard authentication.pendingReAuth?.id == id else { throw WUSTLoginClientError.staleVerification }
        switch outcome {
        case .rejected:
            throw AuthServerReAuthError.rejected(.invalidCode)
        case .verified:
            return try await completeSchoolLogin(using: pending.session, requiringPendingReAuthID: id, destination: pending.destination,
                                                 loginUserAgent: pending.loginUserAgent)
        }
    }

    /// Abandons the pending secondary verification and discards its session. Any in-flight
    /// send/submit for it is cancelled and cannot revive the login afterwards.
    public func cancelReAuthLogin() async {
        guard authentication.pendingReAuth != nil else { return }
        version += 1
        authentication.clearPendingReAuth()
        let task = cancelOperation()
        if let task { _ = await task.result }
    }

    /// 发起短信登录。保留此客户端供后续 loginWithSMSCode 使用。
    public func sendLoginSMSCode(
        to account: String, maxSliderAttempts: Int = 3,
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil
    ) async throws -> Int? {
        do { return try await sendLoginSMSCodeCore(to: account, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics) }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendLoginSMSCodeCore(
        to account: String, maxSliderAttempts: Int = 3,
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil
    ) async throws -> Int? {
        _ = try await run(kind: .login) {
            try await self.performSendLoginSMS(account: account, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics)
        }
        return authentication.pendingSMSLogin?.context.resendAfterSeconds
    }

    /// 在申请验证码的同一客户端提交本次短信登录验证码。
    public func loginWithSMSCode(_ code: String) async throws -> WUSTLoginResult {
        do { return try await loginWithSMSCodeCore(code) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func loginWithSMSCodeCore(_ code: String) async throws -> WUSTLoginResult {
        try await run(kind: .login) {
            try await self.performSMSLogin(code: code)
        }
    }

    private func performSendLoginSMS(
        account: String, maxSliderAttempts: Int,
        diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?
    ) async throws -> WUSTLoginResult {
        authentication.cancelAll()
        let expectedVersion = version
        let candidate = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
        var prepared = false
        defer { if !prepared { candidate.invalidateAndCancel() } }
        let context = try await AuthServerSMSLoginService().sendCode(
            account: account, using: candidate, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics
        )
        try checkActive(expectedVersion)
        authentication.pendingSMSLogin = (context, candidate)
        prepared = true
        return .loginRequired
    }

    private func performSMSLogin(code: String) async throws -> WUSTLoginResult {
        guard let pendingSMSLogin = authentication.pendingSMSLogin else { throw WUSTLoginClientError.verificationNotPending }
        let expectedVersion = version
        let result = try await AuthServerSMSLoginService().login(code: code, context: pendingSMSLogin.context, using: pendingSMSLogin.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        if case .loginNotCompleted(let refreshed) = result {
            self.authentication.pendingSMSLogin = (refreshed, pendingSMSLogin.session)
            throw AuthServerLoginError.loginNotCompleted
        }
        return try await completeSchoolLogin(using: pendingSMSLogin.session)
    }
}
