import Foundation

/// Secondary verification the auth server demands after a correct password.
/// Identified only from the server's actual navigation to `reAuthLoginView.do`; never from
/// local network probing. Kept conceptually separate from password-less SMS login.
public enum AuthServerReAuthMethod: Sendable, Equatable, CustomStringConvertible {
    /// SMS code sent to the account's bound phone (`reAuthType=3`).
    case sms
    /// 通过企业微信接收验证码。
    case weCom
    /// 动态口令。可由已绑定的密钥生成，也可由用户手动输入。
    case otp
    /// Any other method the server offers but this library does not implement.
    case other(String)

    /// The server's `reAuthType` code.
    public var rawValue: String {
        switch self {
        case .sms: "3"
        case .weCom: "4"
        case .otp: "10"
        case .other(let raw): raw
        }
    }

    /// 以服务端返回的原始验证方式标识构造选项。
    public init(rawValue: String) {
        switch rawValue {
        case "3": self = .sms
        case "4": self = .weCom
        case "10": self = .otp
        default: self = .other(rawValue)
        }
    }

    /// 当前客户端是否支持该方式。仅短信和企业微信需要先请求发送验证码。
    public var isSupported: Bool { self == .sms || self == .weCom || self == .otp }

    /// 供调用方阅读的文本表示。
    public var description: String { rawValue }

    /// 供界面展示的名称。
    public var displayName: String {
        switch self {
        case .sms: "短信验证码"
        case .weCom: "企业微信验证码"
        case .otp: "安全令牌OTP"
        case .other: "其他验证方式"
        }
    }
}

/// A pending secondary verification. Carries no password; the user id and salt come from the
/// server-rendered reAuth page and are only meaningful within the same URLSession.
public struct AuthServerReAuthChallenge: Sendable, Equatable, CustomStringConvertible {
    /// 当前操作所属的服务。
    public let service: URL
    /// 本次认证是否要求额外验证。
    public let isMultifactor: Bool
    /// Methods the page offers, in display order. SMS is often under "更多".
    public let availableMethods: [AuthServerReAuthMethod]
    /// The method the server currently has selected (the active tab).
    public let currentMethod: AuthServerReAuthMethod
    /// Masked phone or descriptive account text shown next to the read-only username, if any.
    public let accountHint: String?
    /// Why the server demands verification, derived only from the page's own flags.
    public let reason: AuthServerReAuthReason
    /// `reAuthUserId` from the page; used as `userName` for the SMS request. Not the login name.
    let userID: String

    /// 供调用方阅读的文本表示。
    public var description: String {
        "AuthServerReAuthChallenge(method: \(currentMethod.rawValue), available: \(availableMethods.map(\.rawValue)), multifactor: \(isMultifactor))"
    }
}

/// 学校要求补充验证的原因，包括多因素验证和休眠账号。
public enum AuthServerReAuthReason: Sendable, Equatable {
    /// `isMultifactor=true`: multifactor check demanded for this login (e.g. off-campus IP).
    case multifactor
    /// The auth session slept and must be renewed (page `isSleepAccount=1` without multifactor).
    case sleepAccount
    /// `ipAnomaly>0`: login from an unusual location.
    case ipAnomaly
    /// 当前状态无法确定。
    case unknown
}

/// 验证码错误或当前账号不允许使用该验证方式。
public enum AuthServerReAuthRejection: Sendable, Equatable {
    /// Wrong code; the same challenge remains usable for another attempt.
    case invalidCode
    /// The auth server no longer recognises the pending verification; restart login.
    case unauthorized
    /// A business code this library does not classify. Never treated as acceptance.
    case other(code: String)

    /// 当前步骤的提示信息。
    public var message: String {
        switch self {
        case .invalidCode: "验证码错误，请重新输入。"
        case .unauthorized: "二次验证已失效，请重新登录。"
        case .other: "学校未确认本次验证结果。"
        }
    }
}

/// 补充验证过程中发码、验证或会话失效的原因。
public enum AuthServerReAuthError: Error, Sendable, Equatable, LocalizedError {
    /// The server did not confirm sending the SMS (business `res` other than success).
    case smsNotSent(String)
    /// The server answered the submit with a failure code.
    case rejected(AuthServerReAuthRejection)
    /// The auth session behind the challenge expired; the whole login must restart.
    case challengeExpired
    /// Requested method is not offered by the server for this account.
    case methodUnavailable(AuthServerReAuthMethod)
    /// Requested method exists but is not implemented here (OTP/WeCom).
    case methodNotSupported(AuthServerReAuthMethod)
    /// The server switched to a different method than requested.
    case unexpectedMethod(AuthServerReAuthMethod)

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .smsNotSent: "学校未确认发送二次验证短信，请稍后重试或使用官方网页登录。"
        case .rejected(let rejection): rejection.message
        case .challengeExpired: "本次二次验证已过期，请重新登录。"
        case .methodUnavailable(let method): "学校未向该账号开放\(method.displayName)验证方式。"
        case .methodNotSupported(let method): "\(method.displayName)验证暂不支持，请在官方网页登录中完成。"
        case .unexpectedMethod(let method): "学校切换到了不支持的验证方式（\(method.displayName)）。"
        }
    }
}

/// Result of requesting one SMS for a pending challenge.
public struct AuthServerReAuthSMSReceipt: Sendable, Equatable {
    /// Seconds the server asks to wait before requesting another code (`codeTime`).
    public let resendAfterSeconds: Int?
    /// Masked phone the server echoed back, if any (`data.mobile`).
    public let maskedMobile: String?
    /// Server's human-readable message, trimmed and length-bounded.
    public let message: String?
}

/// 当前短信发送结果，冷却期内应等待后再申请。
public enum AuthServerReAuthSMSSending: Sendable, Equatable {
    /// 验证码发送请求已受理，关联值为回执。
    case sent(AuthServerReAuthSMSReceipt)
    /// `code_time_fail`: not sent because the cooldown has not elapsed; `seconds` is remaining wait.
    case cooldown(seconds: Int?)
}

/// Outcome of submitting a code. `.verified` means the follow-up CAS navigation landed on the
/// service; the JSON answer alone is never enough.
public enum AuthServerReAuthOutcome: Sendable, Equatable {
    /// 验证已通过。
    case verified
    /// 额外验证未通过，关联值说明具体拒绝原因。
    case rejected(AuthServerReAuthRejection)
}

/// Server-side navigation/state that the password response can resolve to.
enum AuthServerPasswordOutcome: Sendable {
    /// Landed on the service with a genuine page (existing behaviour).
    case completed
    /// Landed on the reAuth view: a secondary verification is required.
    case reAuthRequired(AuthServerReAuthChallenge)
}

/// Parses the server-rendered reAuth page and drives SMS secondary verification.
/// All calls must use the same caller-owned session that submitted the password.
public struct AuthServerReAuthService: Sendable {
    /// 创建补充验证服务，接续学校要求的身份核验。
    public init() {}

    static let host = "auth.wust.edu.cn"
    static let viewPath = "/authserver/reAuthCheck/reAuthLoginView.do"
    static let sendPath = "/authserver/dynamicCode/getDynamicCodeByReauth.do"
    static let switchPath = "/authserver/reAuthCheck/changeReAuthType.do"
    static let submitPath = "/authserver/reAuthCheck/reAuthSubmit.do"
    static let otpSendPath = "/authserver/otp/getDynamicCodeByReAuthOtp.do"
    static let otpCheckPath = "/authserver/otp/checkDynamicCodeByReAuthOtp.do"
    static let otpTokenPath = "/authserver/otp/getOtpToken.do"

    /// True when `url` is the official reAuth view with `isMultifactor=true`.
    public static func isMultifactorView(_ url: URL?) -> Bool {
        isView(url, multifactor: true)
    }

    /// True for any official reAuth view (`isMultifactor=true` or plain re-authentication).
    public static func isView(_ url: URL?, multifactor: Bool? = nil) -> Bool {
        guard let url, url.scheme == "https", url.host == host, url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath == viewPath else { return false }
        guard let multifactor else { return true }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { $0.name == "isMultifactor" && $0.value == (multifactor ? "true" : "false") }
    }

    /// Parses the reAuth page. Fails closed: a page without `reAuthParams`, a usable service or a
    /// user id is `invalidForm`, never a half-usable challenge.
    public static func challenge(from data: Data, url: URL) throws -> AuthServerReAuthChallenge {
        do { return try challengeCore(from: data, url: url) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    static func challengeCore(from data: Data, url: URL) throws -> AuthServerReAuthChallenge {
        let html = try AuthServerLoginService.decodePage(data)
        let page = try AuthServerReAuthPageParser.parse(html: html)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let queryService = query.first { $0.name == "service" }?.value
        let service = (page.service ?? queryService).flatMap(URL.init(string:)).flatMap { value -> URL? in
            if value.absoluteString == NoticeURL.campusServiceID { return NoticeURL.campusCallback }
            return value.scheme == "https" && value.host != nil && value.user == nil && value.password == nil ? value : nil
        }
        guard let service else { throw AuthServerLoginError.invalidForm }
        guard let userID = page.userID, !userID.isEmpty else { throw AuthServerLoginError.invalidForm }
        let multifactor = query.contains { $0.name == "isMultifactor" && $0.value == "true" } || page.isMultifactor == true
        let reason: AuthServerReAuthReason
        if multifactor { reason = .multifactor }
        else if page.isSleepAccount == true { reason = .sleepAccount }
        else if (page.ipAnomaly ?? 0) > 0 { reason = .ipAnomaly }
        else { reason = .unknown }
        let current = AuthServerReAuthMethod(rawValue: page.reAuthType ?? "")
        var available = page.types.map(AuthServerReAuthMethod.init(rawValue:))
        if !available.contains(current) { available.insert(current, at: 0) }
        return AuthServerReAuthChallenge(service: service, isMultifactor: multifactor,
            availableMethods: available, currentMethod: current,
            accountHint: page.accountHint, reason: reason, userID: userID)
    }

    // MARK: - SMS

    /// Requests one SMS for the challenge. If the page's active method is not SMS, switches first.
    /// No CAPTCHA is involved on this page (the password login already passed one).
    public func sendSMS(for challenge: AuthServerReAuthChallenge, using session: URLSession,
                        sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthSMSSending {
        do { return try await sendSMSCore(for: challenge, using: session, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendSMSCore(for challenge: AuthServerReAuthChallenge, using session: URLSession,
                        sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthSMSSending {
        try await send(.sms, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
    }

    /// Requests one Enterprise WeChat code (`reAuthType=4`, `reAuthWChatDynamicCodeType`) for the
    /// challenge. This is code-based secondary verification only, not WeCom QR login.
    public func sendWeComCode(for challenge: AuthServerReAuthChallenge, using session: URLSession,
                              sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthSMSSending {
        do { return try await sendWeComCodeCore(for: challenge, using: session, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendWeComCodeCore(for challenge: AuthServerReAuthChallenge, using session: URLSession,
                              sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthSMSSending {
        try await send(.weCom, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
    }

    /// Shared sender: switches the server-side method when needed, then requests one code.
    func send(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge, using session: URLSession,
              sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) async throws -> AuthServerReAuthSMSSending {
        guard method.isSupported else { throw AuthServerReAuthError.methodNotSupported(method) }
        try Task.checkCancellation()
        if challenge.currentMethod != method {
            guard challenge.availableMethods.contains(method) else { throw AuthServerReAuthError.methodUnavailable(method) }
            try await switchMethod(method, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
        }
        let request = try Self.formRequest(path: Self.sendPath,
            fields: ["userName": challenge.userID, "authCodeTypeName": Self.codeTypeName(for: method)],
            referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await AuthServerLoginService.load(request, using: session, limit: 999_999,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        let http = try AuthServerLoginService.http(response)
        guard http.url?.host == Self.host, http.url?.path == Self.sendPath else {
            throw WUSTOperation.sendCode.issue(.redirect, "sendURL")
        }
        return try Self.parseSendResponse(data)
    }

    static func parseSendResponse(_ data: Data) throws -> AuthServerReAuthSMSSending {
        let object = try WUSTOperation.sendCode.object(data)
        let res = try WUSTOperation.sendCode.required(object, "res", as: String.self)
        let codeTime = nonNegativeInt(object["codeTime"])
        let mobile = (object["mobile"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(32)) }
        let message = (object["returnMessage"] as? String).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
        switch res {
        case "success":
            return .sent(AuthServerReAuthSMSReceipt(resendAfterSeconds: codeTime, maskedMobile: mobile, message: message))
        case "wechat_success", "cpdaily_success", "other_success":
            // Sent through the respective channel (WeCom uses a fixed 120 s cooldown).
            return .sent(AuthServerReAuthSMSReceipt(resendAfterSeconds: res == "other_success" ? codeTime : 120, maskedMobile: nil, message: message))
        case "code_time_fail":
            return .cooldown(seconds: codeTime)
        default:
            throw AuthServerReAuthError.smsNotSent(AuthServerReAuthRejection.safeCode(res))
        }
    }

    static func codeTypeName(for method: AuthServerReAuthMethod) -> String {
        switch method {
        case .sms: "reAuthDynamicCodeType"
        case .weCom: "reAuthWChatDynamicCodeType"
        case .other("5"): "reAuthCpdailyDynamicCodeType"
        case .other("11"): "reAuthEmailDynamicCodeType"
        case .other("12"): "reAuthDingTalkDynamicCodeType"
        case .other("13"): "reAuthWeLinkDynamicCodeType"
        case .other("15"): "reAuthWeChatServiceDynamicCodeType"
        case .otp, .other: ""
        }
    }

    /// OTP information learned when the method is switched to OTP. The school does not expose a
    /// reliable "bound / not bound" flag (its own page does not distinguish them), so none is kept.
    public struct OTPBindingState: Sendable, Equatable {
        /// Masked phone / security e-mail the page would use for OTP re-binding verification.
        public let maskedPhone: String?
        /// 经遮蔽的邮箱提示。
        public let maskedEmail: String?
        /// Server wall-clock (`data.systemTime`, `yyyy-MM-dd HH:mm:ss`, fixed Asia/Shanghai),
        /// captured with `receivedAt` so callers can estimate the clock offset.
        public let serverTime: Date?
        /// 客户端收到本次结果的时间。
        public let receivedAt: Date

        /// `server − local` in seconds, rounded to whole seconds (TOTP steps are integral).
        public var clockOffset: TimeInterval? { serverTime.map { $0.timeIntervalSince(receivedAt).rounded() } }
    }

    /// Server wall-clock from the page's own endpoint (public reAuth.js: `contextPath + "/systemTime"`,
    /// `data.systemTime`). Uses the same session as the challenge. The offset is estimated from the
    /// request's start/end midpoint so network latency is centred out.
    public func fetchServerTime(for challenge: AuthServerReAuthChallenge, using session: URLSession) async throws -> (serverTime: Date, receivedAt: Date) {
        do { return try await fetchServerTimeCore(for: challenge, using: session) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func fetchServerTimeCore(for challenge: AuthServerReAuthChallenge, using session: URLSession) async throws -> (serverTime: Date, receivedAt: Date) {
        let request = try Self.formRequest(path: "/authserver/systemTime", fields: [:], referer: Self.viewURL(challenge), ajax: true)
        let started = Date()
        let (data, response) = try await AuthServerLoginService.load(request, using: session, limit: 99_999,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host))
        let finished = Date()
        let http = try AuthServerLoginService.http(response)
        guard http.url?.scheme == "https", http.url?.host == Self.host, http.url?.path == "/authserver/systemTime",
              (http.url?.port ?? 443) == 443 else { throw WUSTOperation.submitCode.issue(.redirect, "systemTimeURL") }
        let object = try WUSTOperation.submitCode.object(data)
        let text = (object["systemTime"] as? String) ?? ((object["data"] as? [String: Any])?["systemTime"] as? String)
        guard let serverTime = Self.parseServerTime(text, now: finished) else { throw AuthServerLoginError.responseFailure(.invalidServerTime) }
        return (serverTime, started.addingTimeInterval(finished.timeIntervalSince(started) / 2))
    }

    /// `yyyy-MM-dd HH:mm:ss` in Asia/Shanghai (the page shows local Beijing time). Nil if unparseable.
    static func parseServerTime(_ text: String?, now: Date) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }

    /// Switches the server-side active method to `method`. Returns the method the server
    /// actually selected; anything other than what was asked fails closed.
    @discardableResult
    /// 在当前验证挑战中切换到学校允许的方式。需要具体切换结果时使用 switchMethodDetailed。
    public func switchMethod(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge,
                             using session: URLSession,
                             sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthMethod {
        do { return try await switchMethodCore(method, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    @discardableResult
    func switchMethodCore(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge,
                             using session: URLSession,
                             sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthMethod {
        try await switchMethodDetailed(method, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics).method
    }

    /// Same as `switchMethod` but also returns the OTP binding state when switching to OTP.
    public func switchMethodDetailed(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge,
                                     using session: URLSession,
                                     sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> (method: AuthServerReAuthMethod, otpBinding: OTPBindingState?) {
        do { return try await switchMethodDetailedCore(method, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    func switchMethodDetailedCore(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge,
                                     using session: URLSession,
                                     sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> (method: AuthServerReAuthMethod, otpBinding: OTPBindingState?) {
        guard method.isSupported else { throw AuthServerReAuthError.methodNotSupported(method) }
        guard challenge.availableMethods.contains(method) else { throw AuthServerReAuthError.methodUnavailable(method) }
        let request = try Self.formRequest(path: Self.switchPath,
            fields: ["isMultifactor": challenge.isMultifactor ? "true" : "false",
                     "reAuthType": method.rawValue, "service": AuthServerNavigation.serviceIdentifier(for: challenge.service)],
            referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await AuthServerLoginService.load(request, using: session, limit: 999_999,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let http = try AuthServerLoginService.http(response)
        guard http.url?.host == Self.host, http.url?.path == Self.switchPath else {
            throw AuthServerLoginError.responseFailure(.invalidMethodResponse)
        }
        let object = try WUSTOperation.submitCode.object(data)
        guard let status = Self.otpBindingStatusCode(object["code"]) else {
            throw WUSTOperation.submitCode.badField(object["code"], "code", expected: String.self)
        }
        guard status == 1 else {
            let message = (object["message"] as? String) ?? ""
            if message.contains("过期") || message.contains("失效") || message.contains("超时") {
                throw AuthServerReAuthError.challengeExpired
            }
            throw AuthServerLoginError.loginNotCompleted
        }
        let inner = try WUSTOperation.submitCode.required(object, "data", as: [String: Any].self)
        guard let selected = Self.otpBindingStatusCode(inner["reAuthType"]).map(String.init) else {
            throw WUSTOperation.submitCode.badField(inner["reAuthType"], "data.reAuthType", expected: String.self)
        }
        let actual = AuthServerReAuthMethod(rawValue: selected)
        guard actual == method else { throw AuthServerReAuthError.unexpectedMethod(actual) }
        if method == .otp {
            let binding = OTPBindingState(
                maskedPhone: (inner["userPhone"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(32)) },
                maskedEmail: (inner["userSecurityEmail"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(64)) },
                serverTime: Self.parseServerTime((inner["systemTime"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(32)) }, now: Date()),
                receivedAt: Date())
            return (actual, binding)
        }
        return (actual, nil)
    }

    // MARK: - OTP binding (recover / rebind)

    /// 绑定动态口令前可用于核验身份的渠道。
    public enum OTPVerificationChannel: String, Sendable, Equatable {
        /// 手机验证。
        case phone = "phone"
        /// 邮箱验证码。
        case email = "email"
    }

    /// Where an OTP-binding code goes. `phone` is the page's default when both exist.
    public struct OTPBindingOptions: Sendable, Equatable {
        /// 当前验证是否支持手机。
        public let phoneAvailable: Bool
        /// 当前验证是否支持邮箱。
        public let emailAvailable: Bool
        /// 经遮蔽的手机号提示。
        public let maskedPhone: String?
        /// 经遮蔽的邮箱提示。
        public let maskedEmail: String?
    }

    /// 动态口令绑定验证码的发送回执，包含重发等待时长。
    public struct OTPBindingCodeReceipt: Sendable, Equatable {
        /// 允许重新发送验证码前需等待的秒数。
        public let resendAfterSeconds: Int?
    }

    /// 配置动态口令时缺少可用渠道或验证码发送失败。
    public enum OTPBindingError: Error, Sendable, Equatable, LocalizedError {
        /// 账号没有可用于 OTP 绑定验证的手机号或邮箱，请联系管理员。
        case noVerificationChannel
        /// `sendFailed(code)`: the school answered with a non-success `errCode` (digits only).
        case sendFailed(String)
        /// The answer was not a recognisable binding response (HTTP status, redirect to another
        /// path, or a body without a numeric `errCode`). Carries the HTTP status for diagnosis.
        case malformedResponse(httpStatus: Int)
        /// 绑定验证码错误或已过期。
        case codeRejected
        /// 学校未签发 OTP 绑定二维码，请使用官方网页完成绑定。
        case tokenFailed
        /// 供调用方展示的本地化错误说明。
        public var errorDescription: String? {
            switch self {
            case .noVerificationChannel: "账号没有可用于 OTP 绑定验证的手机号或邮箱，请联系管理员。"
            case .sendFailed: "学校未确认发送绑定验证码，请稍后重试或使用官方网页。"
            case .malformedResponse: "学校返回了无法识别的绑定响应，请稍后重试或使用官方网页。"
            case .codeRejected: "绑定验证码错误或已过期。"
            case .tokenFailed: "学校未签发 OTP 绑定二维码，请使用官方网页完成绑定。"
            }
        }
    }

    /// Step 1: `POST /otp/getDynamicCodeByReAuthOtp.do` with `showPhoneOrEmail`.
    public func sendOTPBindingCode(channel: OTPVerificationChannel, for challenge: AuthServerReAuthChallenge,
                                   using session: URLSession,
                                   sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> OTPBindingCodeReceipt {
        do { return try await sendOTPBindingCodeCore(channel: channel, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.sendCode.outward(error) }
    }

    func sendOTPBindingCodeCore(channel: OTPVerificationChannel, for challenge: AuthServerReAuthChallenge,
                                   using session: URLSession,
                                   sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> OTPBindingCodeReceipt {
        try Task.checkCancellation()
        let request = try Self.formRequest(path: Self.otpSendPath, fields: ["showPhoneOrEmail": channel.rawValue],
                                           referer: Self.viewURL(challenge), ajax: true)
        var httpStatus: Int?
        do {
            let (data, _) = try await HTTPTransport().bounded(
                request, limit: 999_999, using: session,
                delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics)
            ) { response in
                let http = try AuthServerLoginService.http(response)
                httpStatus = http.statusCode
                guard http.url?.scheme == "https", http.url?.host == Self.host, http.url?.path == Self.otpSendPath,
                      (http.url?.port ?? 443) == 443 else {
                    throw OTPBindingError.malformedResponse(httpStatus: http.statusCode)
                }
            }
            guard let httpStatus else { throw WUSTOperation.submitCode.issue(.unexpectedContent, "http") }
            return try Self.parseOTPBindingSendResponse(data, httpStatus: httpStatus)
        } catch HTTPError.responseTooLarge {
            throw AuthServerLoginError.responseFailure(.responseTooLarge)
        }
    }

    static func parseOTPBindingSendResponse(_ data: Data, httpStatus: Int = 200) throws -> OTPBindingCodeReceipt {
        let object = try WUSTOperation.sendCode.object(data)
        guard let code = otpBindingStatusCode(object["errCode"]) else {
            throw WUSTOperation.sendCode.badField(object["errCode"], "errCode", expected: String.self)
        }
        guard code == 1 else { throw OTPBindingError.sendFailed(String(code)) }
        return OTPBindingCodeReceipt(resendAfterSeconds: Self.nonNegativeInt(object["data"]))
    }

    /// Step 2 + 3: `checkDynamicCodeByReAuthOtp.do` (`checkPhoneCode`, `showPhoneOrEmail`) then, on
    /// `errCode==1`, `getOtpToken.do` (`otpSign=data`). Returns the raw QR image bytes of
    /// `data.otpUrl` (base64 JPEG). The seed inside is never logged; decode only via `OTPQRCodeImporter`.
    public func fetchOTPBindingQRCode(code: String, channel: OTPVerificationChannel, for challenge: AuthServerReAuthChallenge,
                                      using session: URLSession,
                                      sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
                                      stillValid: @Sendable () throws -> Void = {}) async throws -> Data {
        do { return try await fetchOTPBindingQRCodeCore(code: code, channel: channel, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics, stillValid: stillValid) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func fetchOTPBindingQRCodeCore(code: String, channel: OTPVerificationChannel, for challenge: AuthServerReAuthChallenge,
                                      using session: URLSession,
                                      sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
                                      stillValid: @Sendable () throws -> Void = {}) async throws -> Data {
        guard !code.isEmpty, code.count <= 20 else { throw AuthServerLoginError.invalidInput }
        try Task.checkCancellation()
        try stillValid()
        let check = try Self.formRequest(path: Self.otpCheckPath, fields: ["checkPhoneCode": code, "showPhoneOrEmail": channel.rawValue],
                                         referer: Self.viewURL(challenge), ajax: true)
        let (checkData, checkResponse) = try await AuthServerLoginService.load(check, using: session, limit: 999_999,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let checkHTTP = try AuthServerLoginService.http(checkResponse)
        guard checkHTTP.url?.scheme == "https", checkHTTP.url?.host == Self.host, checkHTTP.url?.path == Self.otpCheckPath,
              (checkHTTP.url?.port ?? 443) == 443 else { throw WUSTOperation.submitCode.issue(.redirect, "verificationURL") }
        let checkObject = try WUSTOperation.submitCode.object(checkData)
        guard let errCode = Self.otpBindingStatusCode(checkObject["errCode"]) else {
            throw WUSTOperation.submitCode.badField(checkObject["errCode"], "errCode", expected: Int.self)
        }
        guard errCode == 1, let sign = checkObject["data"] as? String, !sign.isEmpty, sign.utf8.count <= 4_096 else {
            throw OTPBindingError.codeRejected
        }
        // Do not issue a QR for a verification the caller no longer wants.
        try Task.checkCancellation()
        try stillValid()
        let token = try Self.formRequest(path: Self.otpTokenPath, fields: ["otpSign": sign],
                                         referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await AuthServerLoginService.load(token, using: session, limit: 3_999_999,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let http = try AuthServerLoginService.http(response)
        guard http.url?.scheme == "https", http.url?.host == Self.host, http.url?.path == Self.otpTokenPath,
              (http.url?.port ?? 443) == 443 else { throw WUSTOperation.submitCode.issue(.redirect, "verificationURL") }
        let object = try WUSTOperation.submitCode.object(data)
        guard let code = Self.otpBindingStatusCode(object["code"]) else {
            throw WUSTOperation.submitCode.badField(object["code"], "code", expected: Int.self)
        }
        guard code == 1, let inner = object["data"] as? [String: Any],
              let otpURL = inner["otpUrl"] as? String, !otpURL.isEmpty else {
            throw OTPBindingError.tokenFailed
        }
        // The page sets `src="data:image/jpeg;base64,"+otpUrl`; otpUrl is the bare base64 payload.
        let jpeg = otpURL.hasPrefix("data:") ? otpURL : "data:image/jpeg;base64," + otpURL
        guard let image = Data(base64Encoded: jpeg.components(separatedBy: ",").last ?? ""), image.count <= 4_000_000 else {
            throw WUSTOperation.submitCode.issue(.business(.invalidImage), "data.otpUrl")
        }
        return image
    }

    // MARK: - Submit

    /// Submits the SMS code. `.verified` requires the follow-up CAS navigation to land on the
    /// service; the JSON answer alone is never enough. `reAuth_failed` means wrong code and the
    /// challenge stays usable; `reAuth_unauthorized` means the challenge is gone.
    public func submit(_ code: String, for challenge: AuthServerReAuthChallenge, using session: URLSession,
                       trustDevice: Bool = false,
                       sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthOutcome {
        do { return try await submitCore(code, for: challenge, using: session, trustDevice: trustDevice, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.submitCode.outward(error) }
    }

    func submitCore(_ code: String, for challenge: AuthServerReAuthChallenge, using session: URLSession,
                       trustDevice: Bool = false,
                       sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthOutcome {
        guard !code.isEmpty, code.utf8.count <= 20, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw AuthServerLoginError.invalidInput
        }
        guard challenge.currentMethod.isSupported else { throw AuthServerReAuthError.methodNotSupported(challenge.currentMethod) }
        if challenge.currentMethod == .otp {
            // The official page concatenates six single-digit inputs and requires exactly six.
            guard code.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw AuthServerLoginError.invalidInput }
        }
        try Task.checkCancellation()
        if trustDevice {
            let storage = session.configuration.httpCookieStorage
            let url = URL(string: "https://auth.wust.edu.cn/")!
            if storage?.cookies(for: url)?.contains(where: { $0.name == "MULTIFACTOR_BROWSER_FINGERPRINT" }) != true {
                guard storage != nil else { throw AuthServerLoginError.invalidInput }
                Self.installDeviceFingerprint(
                    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), using: storage
                )
            }
        }
        var fields = Self.submitFields(for: challenge, trustDevice: trustDevice)
        if challenge.currentMethod == .otp { fields["otpCode"] = code } else { fields["dynamicCode"] = code }
        let request = try Self.formRequest(path: Self.submitPath, fields: fields, referer: Self.viewURL(challenge), ajax: true)
        // Some deployments answer with navigation instead of JSON. Inspect it before following:
        // a redirect is only a reason to check CAS, never proof that the code was accepted.
        let (data, response) = try await AuthServerLoginService.load(request, using: session, limit: 999_999,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, followsRedirects: false, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        if try Self.isSubmitContinuation(response, for: challenge) {
            try await continueLoginCore(challenge: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
            return .verified
        }
        let http = try AuthServerLoginService.http(response)
        guard http.url?.host == Self.host, http.url?.path == Self.submitPath else {
            throw WUSTOperation.submitCode.issue(.redirect, "submitURL")
        }
        let code = try Self.submitAnswerCode(data)
        switch code {
        case "reAuth_failed":
            // Wrong code: retryable on the same challenge. The server's own text is not surfaced.
            return .rejected(.invalidCode)
        case "reAuth_unauthorized":
            throw AuthServerReAuthError.rejected(.unauthorized)
        default:
            // The public script navigates to /login?service= for every other code. It does not
            // name a success literal, so an unknown code is *unconfirmed*: attempt the CAS
            // follow-up once and let the real service landing decide. Transport errors,
            // cancellation and gateway verification propagate unchanged.
            try Task.checkCancellation()
            let rejection = AuthServerReAuthRejection.other(code: AuthServerReAuthRejection.safeCode(code))
            do {
                try await continueLoginCore(challenge: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
            } catch AuthServerReAuthError.challengeExpired {
                throw AuthServerReAuthError.rejected(rejection)
            } catch AuthServerLoginError.loginNotCompleted {
                throw AuthServerReAuthError.rejected(rejection)
            }
            return .verified
        }
    }

    /// Only recognise navigation from the exact submit endpoint to CAS or the original service.
    /// Keep the original service in continueLogin; never take a new target from Location.
    static func isSubmitContinuation(_ response: URLResponse, for challenge: AuthServerReAuthChallenge) throws -> Bool {
        guard let http = response as? HTTPURLResponse, [301, 302, 303].contains(http.statusCode) else { return false }
        guard let source = http.url, source.scheme == "https", source.host == host,
              (source.port ?? 443) == 443, source.path == submitPath,
              let location = http.value(forHTTPHeaderField: "Location"),
              let target = URL(string: location, relativeTo: source)?.absoluteURL,
              target.scheme == "https", target.user == nil, target.password == nil else {
            throw WUSTOperation.submitCode.issue(.redirect, "location")
        }
        if isView(target) { throw AuthServerReAuthError.challengeExpired }
        let isLogin = target.host == host && (target.port ?? 443) == 443 &&
            ["/authserver/login", "/lyuapServer/login"].contains(target.path)
        let isService = target.host == challenge.service.host &&
            (target.port ?? 443) == (challenge.service.port ?? 443) && target.path == challenge.service.path
        guard isLogin || isService else { throw WUSTOperation.submitCode.issue(.redirect, "service") }
        return true
    }

    /// Only a nonempty string can initiate the CAS follow-up.
    static func submitAnswerCode(_ data: Data) throws -> String {
        struct Answer: Decodable { let code: String }
        let code = try WUSTOperation.submitCode.decode(Answer.self, from: data).code
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WUSTOperation.submitCode.issue(.format, "code")
        }
        return code
    }

    static func installDeviceFingerprint(_ identifier: String, using storage: HTTPCookieStorage?) {
        guard let cookie = HTTPCookie(properties: [
            .name: "MULTIFACTOR_BROWSER_FINGERPRINT",
            .value: identifier, .domain: "auth.wust.edu.cn", .path: "/", .secure: "TRUE",
            .expires: Date().addingTimeInterval(30 * 24 * 60 * 60)
        ]) else { return }
        storage?.setCookie(cookie)
    }

    static func submitFields(for challenge: AuthServerReAuthChallenge, trustDevice: Bool = false) -> [String: String] {
        ["service": AuthServerNavigation.serviceIdentifier(for: challenge.service), "reAuthType": challenge.currentMethod.rawValue,
         "isMultifactor": challenge.isMultifactor ? "true" : "false", "password": "", "dynamicCode": "",
         "uuid": "", "answer1": "", "answer2": "", "otpCode": "",
         "skipTmpReAuth": trustDevice ? "true" : "false"]
    }

    /// The official page navigates to `/authserver/login?service=<service>` after acceptance.
    /// CAS then redirects to the service with a ticket; only landing on the service counts.
    public func continueLogin(challenge: AuthServerReAuthChallenge, using session: URLSession,
                              sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws {
        do { return try await continueLoginCore(challenge: challenge, using: session, sessionDiagnostics: sessionDiagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func continueLoginCore(challenge: AuthServerReAuthChallenge, using session: URLSession,
                              sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws {
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: AuthServerNavigation.serviceIdentifier(for: challenge.service))]
        guard let url = components.url else { throw AuthServerLoginError.invalidInput }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: false, referer: Self.viewURL(challenge))
        let (data, response) = try await AuthServerLoginService.load(request, using: session,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, service: challenge.service, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        if try await AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: data, response: response, service: challenge.service, using: session
        ) { return }
        let http = try AuthServerLoginService.http(response)
        guard let final = http.url else { throw WUSTOperation.submitCode.issue(.missing, "responseURL") }
        try AuthServerNavigation.checkGateway(data: data, url: final)
        if Self.isView(final) { throw AuthServerReAuthError.challengeExpired }
        guard AuthServerNavigation.reachedService(challenge.service, at: final) else {
            throw AuthServerLoginError.loginNotCompleted
        }
        try AuthServerNavigation.checkServiceLanding(data: data, url: final)
    }

    // MARK: - Request helpers

    static func viewURL(_ challenge: AuthServerReAuthChallenge) -> URL {
        var components = URLComponents(string: "https://auth.wust.edu.cn" + viewPath)!
        components.queryItems = [URLQueryItem(name: "isMultifactor", value: challenge.isMultifactor ? "true" : "false"),
                                 URLQueryItem(name: "service", value: AuthServerNavigation.serviceIdentifier(for: challenge.service))]
        return components.url ?? URL(string: "https://auth.wust.edu.cn" + viewPath)!
    }

    static func formRequest(path: String, fields: [String: String], referer: URL, ajax: Bool) throws -> URLRequest {
        guard let url = URL(string: "https://auth.wust.edu.cn" + path) else { throw AuthServerLoginError.invalidInput }
        var form = URLComponents()
        form.queryItems = fields.keys.sorted().map { URLQueryItem(name: $0, value: fields[$0]) }
        guard let encoded = form.percentEncodedQuery else { throw AuthServerLoginError.invalidForm }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: ajax, referer: referer)
        request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(encoded.replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }

    // The school's web client accepts both numeric and string status codes for OTP binding.
    static func otpBindingStatusCode(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(number.stringValue)
    }

    private static func nonNegativeInt(_ value: Any?) -> Int? {
        JSONScalar.integer(value).flatMap { $0 >= 0 ? $0 : nil }
    }
}

extension AuthServerReAuthRejection {
    /// Only short identifier-like codes are surfaced; never free text from the server.
    static func safeCode(_ code: String) -> String {
        code.range(of: #"\A[A-Za-z0-9_]{1,32}\z"#, options: .regularExpression) != nil ? code : "UNKNOWN"
    }
}
