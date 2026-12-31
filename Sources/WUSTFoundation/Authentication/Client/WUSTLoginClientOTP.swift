import Foundation

// Local OTP policy and storage. A pending school challenge remains owned by the login attempt.
struct OTPManager: Sendable {
    let store: any OTPSecretStore
    let account: String

    func load() throws -> OTPSecret? { try store.load(account: account, host: WUSTLoginClient.otpHost) }
    func save(_ secret: OTPSecret) throws { try store.save(secret, account: account, host: WUSTLoginClient.otpHost) }
    func delete() throws { try store.delete(account: account, host: WUSTLoginClient.otpHost) }

    static func parse(_ source: WUSTLoginClient.OTPImportSource) throws -> OTPSecret {
        let secret: OTPSecret
        switch source {
        case .uri(let text): secret = try OTPURIImporter.parse(text)
        case .qrImage(let data): secret = try OTPQRCodeImporter.importSecret(fromImageData: data)
        }
        guard secret.parameters.digits == 6 else { throw WUSTLoginClient.OTPConfirmationError.unsupportedDigits(secret.parameters.digits) }
        return secret
    }

    static func matches(_ code: String, secret: OTPSecret, at date: Date) -> Bool {
        guard code.count == secret.parameters.digits else { return false }
        for step in -1...1 {
            if let generated = try? secret.code(at: date.addingTimeInterval(TimeInterval(step) * secret.parameters.period)),
               generated == code { return true }
        }
        return false
    }
}

extension WUSTLoginClient {
    /// Sendable hand-off for a value produced inside the gated `run` closure.
    private final class ResultBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? { lock.lock(); defer { lock.unlock() }; return stored }
        func set(_ value: Value) { lock.lock(); stored = value; lock.unlock() }
    }

    // MARK: - OTP (security token) secondary verification
    //
    // Every network step below runs through `run(kind: .login)`, the same operation gate the
    // password/SMS paths use, so concurrent OTP steps (or a login/logout in between) are mutually
    // exclusive. Each step also re-checks the pending challenge id and generation after every await.
    // The actor's isolation alone is *not* relied on for mutual exclusion.

    /// 本机当前账号的动态口令配置状态。
    public enum OTPStatus: Sendable, Equatable {
        /// No confirmed secret for this account on this client.
        case notConfigured
        /// 本机已有动态口令，关联值提供签发方和账号标签。
        case configured(issuer: String?, accountLabel: String?)
    }

    /// Whether a *confirmed* OTP secret is stored for this account. This says nothing about
    /// the school's own binding state (see `pendingOTPBinding`).
    public func otpStatus() -> OTPStatus {
        do { return try checkedOTPStatus() }
        catch {
            ParsingDiagnostics.recordFallback(error)
            return .notConfigured
        }
    }

    /// Prefer this method when the caller must distinguish a missing key from a failed read.
    public func checkedOTPStatus() throws -> OTPStatus {
        do { return try checkedOTPStatusCore() }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func checkedOTPStatusCore() throws -> OTPStatus {
        let secret = try otp.load()
        guard let secret else { return .notConfigured }
        return .configured(issuer: secret.issuer, accountLabel: secret.accountLabel)
    }

    /// Removes the stored OTP secret. Distinct from `logout()`: session cookies are untouched.
    public func deleteOTPSecret() throws {
        do { return try deleteOTPSecretCore() }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func deleteOTPSecretCore() throws {
        try otp.delete()
    }

    /// Server-side OTP binding state of the pending challenge, if already known.
    /// `clockOffset` is nil when the server clock could not be read (local clock in use).
    public var pendingOTPBinding: AuthServerReAuthService.OTPBindingState? { authentication.pendingReAuth?.otpBinding }

    /// Selects OTP as the method for the pending challenge (no code is sent). Learns the binding
    /// verification channels (masked phone/e-mail) and the server clock offset. Fails if OTP is not offered.
    public func selectOTPMethod() async throws -> AuthServerReAuthService.OTPBindingState? {
        do { return try await selectOTPMethodCore() }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func selectOTPMethodCore() async throws -> AuthServerReAuthService.OTPBindingState? {
        guard let id = authentication.pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        let result = ResultBox<AuthServerReAuthService.OTPBindingState?>()
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) {
            result.set(try await self.performSelectOTP(id: id))
            return .loginRequired
        }
        return result.value ?? nil
    }

    /// Internal, non-gated body used by the automatic OTP path (already inside `run`).
    func performSelectOTP(id: UUID) async throws -> AuthServerReAuthService.OTPBindingState? {
        guard let held = authentication.pendingReAuth, held.id == id else { throw WUSTLoginClientError.staleVerification }
        let expectedVersion = version
        guard held.challenge.availableMethods.contains(.otp) else { throw AuthServerReAuthError.methodUnavailable(.otp) }
        let switched = try await AuthServerReAuthService().switchMethodDetailed(.otp, for: held.challenge, using: held.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        // The server clock the page itself uses comes from POST /authserver/systemTime (public
        // reAuth.js). If it cannot be read, the binding's `systemTime` is used if present; otherwise
        // the local clock is used and `clockOffset` is nil (the App must not claim it was synced).
        let binding: AuthServerReAuthService.OTPBindingState?
        do {
            let clock = try await AuthServerReAuthService().fetchServerTime(for: held.challenge, using: held.session)
            binding = AuthServerReAuthService.OTPBindingState(
                maskedPhone: switched.otpBinding?.maskedPhone, maskedEmail: switched.otpBinding?.maskedEmail,
                serverTime: clock.serverTime, receivedAt: clock.receivedAt)
        } catch is CancellationError { throw CancellationError() }
        catch {
            try checkActive(expectedVersion)
            ParsingDiagnostics.recordFallback(error)
            binding = switched.otpBinding
        }
        try checkActive(expectedVersion)
        guard var current = authentication.pendingReAuth, current.id == id else { throw WUSTLoginClientError.staleVerification }
        current.otpBinding = binding
        current.challenge = Self.asMethod(current.challenge, method: .otp, hint: nil)
        authentication.pendingReAuth = current
        return switched.otpBinding
    }

    /// OTP binding channels the page offers (phone is the default when both exist). Requires
    /// `selectOTPMethod()` first.
    public func otpBindingOptions() -> AuthServerReAuthService.OTPBindingOptions? {
        guard let binding = authentication.pendingReAuth?.otpBinding else { return nil }
        return AuthServerReAuthService.OTPBindingOptions(phoneAvailable: binding.maskedPhone != nil,
            emailAvailable: binding.maskedEmail != nil, maskedPhone: binding.maskedPhone, maskedEmail: binding.maskedEmail)
    }

    /// Step 1 of binding/recovery: sends a verification code to the user's phone or e-mail.
    /// Only after the user explicitly confirmed the send.
    public func sendOTPBindingCode(channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> AuthServerReAuthService.OTPBindingCodeReceipt {
        do { return try await sendOTPBindingCodeCore(channel: channel) }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendOTPBindingCodeCore(channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> AuthServerReAuthService.OTPBindingCodeReceipt {
        guard let id = authentication.pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        let receipt = ResultBox<AuthServerReAuthService.OTPBindingCodeReceipt>()
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) {
            receipt.set(try await self.performSendOTPBinding(id: id, channel: channel))
            return .loginRequired
        }
        guard let value = receipt.value else { throw WUSTLoginClientError.verificationNotPending }
        return value
    }

    private func performSendOTPBinding(id: UUID, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> AuthServerReAuthService.OTPBindingCodeReceipt {
        guard let pending = authentication.pendingReAuth, pending.id == id else { throw WUSTLoginClientError.staleVerification }
        guard pending.challenge.currentMethod == .otp else { throw WUSTLoginClientError.verificationMethodMismatch }
        let expectedVersion = version
        let receipt = try await AuthServerReAuthService().sendOTPBindingCode(channel: channel, for: pending.challenge, using: pending.session, sessionDiagnostics: sessionDiagnostics)
        try checkActive(expectedVersion)
        guard authentication.pendingReAuth?.id == id else { throw WUSTLoginClientError.staleVerification }
        return receipt
    }

    /// Step 2 + 3: validates the binding code and returns the raw QR image the school issues
    /// (`data:image/jpeg;base64,…` bytes). Treat as sensitive; show it to the user so the token
    /// app can scan it. The secret is not stored here. Cancellation between the school's
    /// verification and QR issuance aborts before the QR is requested.
    public func fetchOTPBindingQRCode(code: String, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> Data {
        do { return try await fetchOTPBindingQRCodeCore(code: code, channel: channel) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func fetchOTPBindingQRCodeCore(code: String, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> Data {
        guard let id = authentication.pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        let image = ResultBox<Data>()
        _ = try await run(kind: .login, cancelOnCallerCancellation: true) {
            image.set(try await self.performFetchOTPBindingQR(id: id, code: code, channel: channel))
            return .loginRequired
        }
        guard let value = image.value else { throw WUSTLoginClientError.verificationNotPending }
        return value
    }

    private func performFetchOTPBindingQR(id: UUID, code: String, channel: AuthServerReAuthService.OTPVerificationChannel) async throws -> Data {
        guard let pending = authentication.pendingReAuth, pending.id == id else { throw WUSTLoginClientError.staleVerification }
        guard pending.challenge.currentMethod == .otp else { throw WUSTLoginClientError.verificationMethodMismatch }
        let expectedVersion = version
        // Between the school's code check and QR issuance this closure runs: logout/cancel
        // cancel the gated task, so cancellation here means "do not issue the QR".
        let image = try await AuthServerReAuthService().fetchOTPBindingQRCode(code: code, channel: channel, for: pending.challenge,
            using: pending.session, sessionDiagnostics: sessionDiagnostics) { try Task.checkCancellation() }
        try checkActive(expectedVersion)
        guard authentication.pendingReAuth?.id == id else { throw WUSTLoginClientError.staleVerification }
        return image
    }

    /// 用于导入动态口令的配置链接或二维码图片。
    public enum OTPImportSource: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        /// A standard `otpauth://` URI pasted by the user (or a school QR link in that format).
        case uri(String)
        /// QR image data (JPEG/PNG bytes or a `data:` URL) to decode.
        case qrImage(Data)

        /// 供调用方阅读的文本表示。
        public var description: String {
            switch self {
            case .uri: "OTPImportSource.uri(<redacted>)"
            case .qrImage(let data): "OTPImportSource.qrImage(\(data.count) bytes)"
            }
        }
        /// 供调试器展示的文本表示。
        public var debugDescription: String { description }
    }

    /// Imports a candidate secret **into memory only** for the pending challenge. It becomes
    /// usable only after `confirmOTPImport(code:)` succeeded locally and at the school.
    /// The school's token is six digits; a secret with a different digit count is rejected here
    /// rather than at the first HTTP submission.
    public func importOTP(_ source: OTPImportSource) async throws -> OTPSecret {
        do { return try await importOTPCore(source) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func importOTPCore(_ source: OTPImportSource) async throws -> OTPSecret {
        guard var held = authentication.pendingReAuth else { throw WUSTLoginClientError.verificationNotPending }
        let secret = try OTPManager.parse(source)
        held.importedOTP = secret
        authentication.pendingReAuth = held
        return secret
    }

    /// 确认动态口令时的位数限制或本机校验失败。
    public enum OTPConfirmationError: Error, Sendable, Equatable, LocalizedError {
        /// The user's code did not match what this secret generates for the current step ±1.
        case localMismatch
        /// 动态口令位数不受支持，保留原始位数。
        case unsupportedDigits(Int)
        /// 供调用方展示的本地化错误说明。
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
    public func confirmOTPImport(code: String, trustDevice: Bool = false) async throws -> WUSTLoginResult {
        do { return try await confirmOTPImportCore(code: code, trustDevice: trustDevice) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    func confirmOTPImportCore(code: String, trustDevice: Bool = false) async throws -> WUSTLoginResult {
        guard let id = authentication.pendingReAuth?.id, let candidate = authentication.pendingReAuth?.importedOTP else {
            throw WUSTLoginClientError.verificationNotPending
        }
        guard candidate.parameters.digits == 6 else { throw OTPConfirmationError.unsupportedDigits(candidate.parameters.digits) }
        let reference = otpReferenceDate()
        guard Self.otpCode(code, matches: candidate, at: reference) else { throw OTPConfirmationError.localMismatch }
        return try await run(kind: .login, cancelOnCallerCancellation: true) {
            try await self.performOTPSubmit(id: id, secret: candidate, persistOnSuccess: true, trustDevice: trustDevice)
        }
    }

    /// Verifies with the stored OTP secret. Bounded attempts; on mismatch the secret is kept
    /// and the caller may fall back to SMS/WeCom.
    public func submitReAuthOTPCode(trustDevice: Bool = false) async throws -> WUSTLoginResult {
        do { return try await submitReAuthOTPCodeCore(trustDevice: trustDevice) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    func submitReAuthOTPCodeCore(trustDevice: Bool = false) async throws -> WUSTLoginResult {
        guard let id = authentication.pendingReAuth?.id else { throw WUSTLoginClientError.verificationNotPending }
        guard let secret = try otp.load() else {
            throw OTPNotConfiguredError()
        }
        return try await run(kind: .login, cancelOnCallerCancellation: true) {
            try await self.performOTPSubmit(id: id, secret: secret, persistOnSuccess: false, trustDevice: trustDevice)
        }
    }

    /// 需要动态口令但本机没有对应配置。
    public struct OTPNotConfiguredError: Error, Sendable, Equatable, LocalizedError {
        /// 表示当前账号没有可用的动态口令配置。
        public init() {}
        /// 供调用方展示的本地化错误说明。
        public var errorDescription: String? { "尚未配置 OTP 安全令牌，请先绑定或导入。" }
    }

    /// 动态口令被拒绝或已用尽允许的验证次数。
    public enum OTPVerificationError: Error, Sendable, Equatable, LocalizedError {
        /// Bounded attempts exhausted for this challenge; fall back to another method.
        case attemptsExhausted
        /// Rejected by the school. Secret kept.
        case rejectedByServer

        /// 供调用方展示的本地化错误说明。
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
        now.addingTimeInterval(authentication.pendingReAuth?.otpBinding?.clockOffset ?? 0)
    }

    func performOTPSubmit(id: UUID, secret: OTPSecret, persistOnSuccess: Bool, stepOffset: Int = 0, trustDevice: Bool = false) async throws -> WUSTLoginResult {
        guard var held = authentication.pendingReAuth, held.id == id else { throw WUSTLoginClientError.staleVerification }
        guard held.challenge.currentMethod == .otp else { throw AuthServerReAuthError.methodNotSupported(held.challenge.currentMethod) }
        guard held.otpAttempts < Self.maxOTPAttempts else { throw OTPVerificationError.attemptsExhausted }
        held.otpAttempts += 1
        authentication.pendingReAuth = held
        let expectedVersion = version
        let code = try secret.code(at: otpReferenceDate().addingTimeInterval(TimeInterval(stepOffset) * secret.parameters.period))
        let outcome: AuthServerReAuthOutcome
        do {
            outcome = try await AuthServerReAuthService().submitCore(code, for: held.challenge, using: held.session, trustDevice: trustDevice, sessionDiagnostics: sessionDiagnostics)
        } catch let error as AuthServerReAuthError {
            if authentication.pendingReAuth?.id == id, case .rejected(.unauthorized) = error { authentication.clearPendingReAuth() }
            throw error
        }
        try checkActive(expectedVersion)
        guard var current = authentication.pendingReAuth, current.id == id else { throw WUSTLoginClientError.staleVerification }
        switch outcome {
        case .rejected:
            if current.otpAttempts >= Self.maxOTPAttempts { throw OTPVerificationError.attemptsExhausted }
            throw OTPVerificationError.rejectedByServer
        case .verified:
            if persistOnSuccess { try otp.save(secret) }
            current.importedOTP = nil
            authentication.pendingReAuth = current
            do {
                return try await completeSchoolLogin(using: current.session, requiringPendingReAuthID: id, destination: current.destination,
                                                     loginUserAgent: current.loginUserAgent)
            } catch {
                try Task.checkCancellation()
                authentication.automaticReAuthFailure = AutomaticReAuthFailure(stage: .completeLogin, error: error)
                throw error
            }
        }
    }

    /// Confirms a user-entered code against a candidate secret locally (±1 time step for clock
    /// skew, on top of the server offset already applied to `date`).
    public static func otpCode(_ code: String, matches secret: OTPSecret, at date: Date) -> Bool {
        OTPManager.matches(code, secret: secret, at: date)
    }
}
