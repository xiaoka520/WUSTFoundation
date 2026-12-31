import Foundation

/// 人工滑块验证的并发、过期和校验错误。
public enum ManualSliderCaptchaError: Error, Sendable, Equatable, LocalizedError {
    /// 滑块验证正在进行中。
    case operationInProgress
    /// 请先完成滑块验证。
    case verificationRequired
    /// 滑块验证已过期，请刷新后重试。
    case expired
    /// 滑动操作无效，请重新拖动滑块。
    case invalidGesture
    /// 滑块验证图片无效。
    case invalidImage
    /// 无法加载滑块验证组件。
    case webComponentUnavailable

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .operationInProgress: "滑块验证正在进行中。"
        case .verificationRequired: "请先完成滑块验证。"
        case .expired: "滑块验证已过期，请刷新后重试。"
        case .invalidGesture: "滑动操作无效，请重新拖动滑块。"
        case .invalidImage: "滑块验证图片无效。"
        case .webComponentUnavailable: "无法加载滑块验证组件。"
        }
    }
}

/// Password-login session bound to a user-operated official web CAPTCHA.
public actor ManualSliderCaptchaSession: Identifiable {
    /// 当前资源在所属业务范围内的标识。
    public nonisolated let id = UUID()
    private let transport: URLSession
    private nonisolated let lifetime: ManualCaptchaLifetime
    private let now: @Sendable () -> Date
    private var busy = false
    private var consumed = false
    private var preparation: ManualAuthServerLoginPreparation?
    private var pendingWeb: (id: UUID, created: Date)?
    private var verifiedAt: Date?
    private var lastOutcome: AuthServerPasswordOutcome?

    init(using session: URLSession, now: @escaping @Sendable () -> Date = { Date() }) {
        transport = session
        lifetime = ManualCaptchaLifetime(session: session)
        self.now = now
    }
    deinit { lifetime.cancel() }
    /// Cancels this verification. After the transport was handed over for secondary
    /// verification this is a no-op for the transport: the owning client now decides its life.
    public nonisolated func cancel() { lifetime.cancel() }

    func webConfiguration() async throws -> ManualSliderWebConfiguration {
        try checkActive()
        guard !busy else { throw ManualSliderCaptchaError.operationInProgress }
        busy = true
        defer { busy = false }
        pendingWeb = nil
        preparation = nil
        verifiedAt = nil
        let form = try await AuthServerLoginService().prepareManualLogin(using: transport)
        try checkActive()
        preparation = form
        let id = UUID()
        if form.html == nil { verifiedAt = now() }
        else { pendingWeb = (id, now()) }
        return ManualSliderWebConfiguration(id: id, loginURL: form.loginURL,
            cookies: transport.configuration.httpCookieStorage?.cookies ?? [], alreadyAuthenticated: form.html == nil)
    }

    /// Used only by the private WKWebView bridge after observing an actual successful server response.
    func acceptWebVerification(id: UUID, pageURL: URL, cookies: [HTTPCookie]) throws {
        try checkActive()
        guard !busy else { throw ManualSliderCaptchaError.operationInProgress }
        guard let pendingWeb, pendingWeb.id == id, let original = preparation else {
            throw ManualSliderCaptchaError.verificationRequired
        }
        try checkFresh(pendingWeb.created)
        guard OfficialSliderWebPage.isComponentURL(pageURL) else {
            throw WUSTOperation.login.issue(.redirect, "componentURL")
        }
        let host = original.loginURL.host ?? ""
        let authCookies = cookies.filter { Self.isLoginCookie($0, host: host) }
        guard !authCookies.isEmpty, let storage = transport.configuration.httpCookieStorage else {
            throw WUSTOperation.login.issue(.missing, "cookies")
        }
        // Only CAPTCHA requests run in WebKit. Keep the original native login form/execution;
        // no second login-page GET is allowed to rotate that form underneath this session.
        for cookie in storage.cookies ?? [] where Self.isLoginCookie(cookie, host: host) {
            storage.deleteCookie(cookie)
        }
        storage.setCookies(authCookies, for: original.loginURL, mainDocumentURL: original.loginURL)
        self.pendingWeb = nil
        verifiedAt = now()
    }

    struct Completion: Sendable {
        let outcome: AuthServerPasswordOutcome
        let cookies: [HTTPCookie]
    }

    /// Submits the password on the same session. `.reAuthRequired` leaves the session alive and
    /// the caller must take it with `detachTransport()`; otherwise the lifetime is cancelled.
    func complete(username: String, password: String, sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> Completion {
        try checkActive()
        guard !busy else { throw ManualSliderCaptchaError.operationInProgress }
        guard let verifiedAt, let preparation else { throw ManualSliderCaptchaError.verificationRequired }
        guard !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        try checkFresh(verifiedAt)
        consumed = true
        var retain = false
        defer { if !retain { lifetime.cancel() } }
        let outcome = try await AuthServerLoginService().submitManuallyVerifiedLogin(username: username, password: password,
            preparation: preparation, using: transport, sessionDiagnostics: sessionDiagnostics)
        try Task.checkCancellation()
        guard !lifetime.isCancelled else { throw CancellationError() }
        if case .reAuthRequired = outcome { retain = true; lastOutcome = outcome }
        return Completion(outcome: outcome, cookies: transport.configuration.httpCookieStorage?.cookies ?? [])
    }

    /// Transfers ownership of the still-authenticated session to the caller for secondary
    /// verification. Only valid after `complete` returned `.reAuthRequired`. After this,
    /// `cancel()` and deinit of this verification no longer touch the transport.
    func detachTransport() -> URLSession? {
        guard consumed, case .reAuthRequired = lastOutcome, !lifetime.isCancelled else { return nil }
        guard lifetime.handOver() else { return nil }
        return transport
    }

    private func checkActive() throws {
        try Task.checkCancellation()
        guard !lifetime.isCancelled else { throw CancellationError() }
        guard !consumed else { throw ManualSliderCaptchaError.verificationRequired }
    }
    private nonisolated static func isLoginCookie(_ cookie: HTTPCookie, host: String) -> Bool {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return domain == host || (cookie.domain.hasPrefix(".") && domain == "wust.edu.cn" && host.hasSuffix(".wust.edu.cn"))
    }
    private func checkFresh(_ date: Date) throws {
        let age = now().timeIntervalSince(date)
        guard age >= 0, age < 120 else { throw ManualSliderCaptchaError.expired }
    }
}

struct ManualSliderWebConfiguration: Sendable {
    let id: UUID
    let loginURL: URL
    let cookies: [HTTPCookie]
    let alreadyAuthenticated: Bool
}

private final class ManualCaptchaLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handedOver = false
    private let session: URLSession
    init(session: URLSession) { self.session = session }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    /// Marks the session as owned elsewhere. Returns false if already cancelled.
    func handOver() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        handedOver = true
        return true
    }
    func cancel() {
        lock.lock()
        let shouldCancel = !cancelled && !handedOver
        cancelled = true
        lock.unlock()
        if shouldCancel { session.invalidateAndCancel() }
    }
}

struct ManualAuthServerLoginPreparation: Sendable {
    let loginURL: URL
    let service: URL
    let html: String?
}
