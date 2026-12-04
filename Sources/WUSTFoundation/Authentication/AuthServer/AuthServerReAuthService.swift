import Foundation
import SwiftSoup

/// Secondary verification the auth server demands after a correct password.
/// Identified only from the server's actual navigation to `reAuthLoginView.do`; never from
/// local network probing. Kept conceptually separate from password-less SMS login.
public enum AuthServerReAuthMethod: Sendable, Equatable, CustomStringConvertible {
    /// SMS code sent to the account's bound phone (`reAuthType=3`).
    case sms
    /// Enterprise WeChat code (`reAuthType=4`), reserved.
    case weCom
    /// Hardware token OTP (`reAuthType=10`), reserved for later research.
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

    public init(rawValue: String) {
        switch rawValue {
        case "3": self = .sms
        case "4": self = .weCom
        case "10": self = .otp
        default: self = .other(rawValue)
        }
    }

    /// Methods this library can drive on the reAuth page (code sent to the user, entered here).
    public var isSupported: Bool { self == .sms || self == .weCom || self == .otp }

    public var description: String { rawValue }

    public var displayName: String {
        switch self {
        case .sms: "短信验证码"
        case .weCom: "企业微信验证码"
        case .otp: "安全令牌OTP"
        case .other(let raw): "其他方式(\(AuthServerReAuthRejection.safeCode(raw)))"
        }
    }
}

/// A pending secondary verification. Carries no password; the user id and salt come from the
/// server-rendered reAuth page and are only meaningful within the same URLSession.
public struct AuthServerReAuthChallenge: Sendable, Equatable, CustomStringConvertible {
    public let service: URL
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

    public var description: String {
        "AuthServerReAuthChallenge(method: \(currentMethod.rawValue), available: \(availableMethods.map(\.rawValue)), multifactor: \(isMultifactor))"
    }
}

public enum AuthServerReAuthReason: Sendable, Equatable {
    /// `isMultifactor=true`: multifactor check demanded for this login (e.g. off-campus IP).
    case multifactor
    /// The auth session slept and must be renewed (page `isSleepAccount=1` without multifactor).
    case sleepAccount
    /// `ipAnomaly>0`: login from an unusual location.
    case ipAnomaly
    case unknown
}

public enum AuthServerReAuthRejection: Sendable, Equatable {
    /// Wrong code; the same challenge remains usable for another attempt.
    case invalidCode
    /// The auth server no longer recognises the pending verification; restart login.
    case unauthorized
    /// A business code this library does not classify. Never treated as acceptance.
    case other(code: String)

    public var message: String {
        switch self {
        case .invalidCode: "验证码错误，请重新输入。"
        case .unauthorized: "二次验证已失效，请重新登录。"
        case .other(let code): "学校未完成二次验证（业务码 \(code)）。"
        }
    }
}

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

public enum AuthServerReAuthSMSSending: Sendable, Equatable {
    case sent(AuthServerReAuthSMSReceipt)
    /// `code_time_fail`: not sent because the cooldown has not elapsed; `seconds` is remaining wait.
    case cooldown(seconds: Int?)
}

/// Outcome of submitting a code. `.verified` means the follow-up CAS navigation landed on the
/// service; the JSON answer alone is never enough.
public enum AuthServerReAuthOutcome: Sendable, Equatable {
    case verified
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
        guard data.count < 12_000_000, let html = String(data: data, encoding: .utf8) else {
            throw AuthServerLoginError.invalidResponse
        }
        let page = try reAuthPage(html: html)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let queryService = query.first { $0.name == "service" }?.value
        let service = try (page.service ?? queryService).flatMap(URL.init(string:)).flatMap { value -> URL? in
            value.scheme == "https" && value.host != nil && value.user == nil && value.password == nil ? value : nil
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

    // MARK: - Page model

    struct Page {
        var service: String?
        var isMultifactor: Bool?
        var isSleepAccount: Bool?
        var ipAnomaly: Int?
        var reAuthType: String?
        var userID: String?
        var types: [String] = []
        var accountHint: String?
    }

    static func reAuthPage(html: String) throws -> Page {
        let document = try SwiftSoup.parse(html)
        var page = Page()
        for script in try document.select("script") {
            let source = script.data()
            guard source.contains("reAuthParams") else { continue }
            page.service = javaScriptString(in: source, key: "service")
            page.isMultifactor = javaScriptString(in: source, key: "isMultifactor").map { $0 == "true" }
            page.isSleepAccount = javaScriptString(in: source, key: "isSleepAccount").map { $0 == "1" }
            page.ipAnomaly = javaScriptString(in: source, key: "ipAnomaly").flatMap { Int($0) }
                ?? javaScriptLiteral(in: source, key: "ipAnomaly").flatMap { Int($0) }
            page.reAuthType = javaScriptString(in: source, key: "reAuthType")
                ?? javaScriptLiteral(in: source, key: "reAuthType").flatMap { Int($0).map(\.description) }
            page.userID = javaScriptString(in: source, key: "reAuthUserId")
                ?? javaScriptLiteral(in: source, key: "reAuthUserId").flatMap { Int($0).map(\.description) }
            break
        }
        // Method tabs: `<div class="reauth-tab-item" data-type="3" data-name="短信验证码">`
        // and "more" items `<a class="reauth-tab-more-item" id="3" data-name="短信验证码">`.
        var types: [String] = []
        for element in try document.select("[data-type], .reauth-tab-more-item[id]") {
            let raw = try element.hasAttr("data-type") ? element.attr("data-type") : element.attr("id")
            guard (1...3).contains(raw.count), raw.allSatisfy(\.isNumber), !types.contains(raw) else { continue }
            types.append(raw)
        }
        page.types = types
        // Read-only account display next to the username input, e.g. "张三 138****0000".
        if let input = try document.getElementById("username"), try input.hasAttr("disabled") {
            let value = try input.attr("value").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { page.accountHint = String(value.prefix(64)) }
        }
        return page
    }

    /// `"key":"value"` for string-valued keys inside the reAuthParams object.
    static func javaScriptString(in source: String, key: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""\#(key)"\s*:\s*"((?:\\.|[^"\\])*)""#) else { return nil }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, range: range), match.numberOfRanges > 1,
              let raw = Range(match.range(at: 1), in: source) else { return nil }
        return javaScriptUnescape(String(source[raw]))
    }

    /// Unquoted literal such as `"ipAnomaly":0` or `"reAuthType":4`.
    static func javaScriptLiteral(in source: String, key: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""\#(key)"\s*:\s*([^,}\r\n]+)"#) else { return nil }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, range: range), match.numberOfRanges > 1,
              let raw = Range(match.range(at: 1), in: source) else { return nil }
        return String(source[raw]).trimmingCharacters(in: .whitespaces)
    }

    static func javaScriptUnescape(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        var result = ""
        var iterator = value.makeIterator()
        while let char = iterator.next() {
            guard char == "\\" else { result.append(char); continue }
            switch iterator.next() {
            case "/": result.append("/")
            case "\\": result.append("\\")
            case "\"": result.append("\"")
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "t": result.append("\t")
            case "u":
                var hex = ""
                for _ in 0..<4 { if let digit = iterator.next() { hex.append(digit) } }
                if let scalar = UInt32(hex, radix: 16), let unicode = Unicode.Scalar(scalar) { result.unicodeScalars.append(unicode) }
            case .some(let other): result.append(other)
            case nil: break
            }
        }
        return result
    }

    // MARK: - SMS

    /// Requests one SMS for the challenge. If the page's active method is not SMS, switches first.
    /// No CAPTCHA is involved on this page (the password login already passed one).
    public func sendSMS(for challenge: AuthServerReAuthChallenge, using session: URLSession,
                        sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthSMSSending {
        try await send(.sms, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
    }

    /// Requests one Enterprise WeChat code (`reAuthType=4`, `reAuthWChatDynamicCodeType`) for the
    /// challenge. This is code-based secondary verification only, not WeCom QR login.
    public func sendWeComCode(for challenge: AuthServerReAuthChallenge, using session: URLSession,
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
        let (data, response) = try await session.data(for: request, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        let http = try AuthServerLoginService.http(response)
        guard http.url?.host == Self.host, http.url?.path == Self.sendPath, data.count < 1_000_000 else {
            throw AuthServerLoginError.invalidResponse
        }
        return try Self.parseSendResponse(data)
    }

    static func parseSendResponse(_ data: Data) throws -> AuthServerReAuthSMSSending {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let res = object["res"] as? String else {
            throw AuthServerLoginError.invalidResponse
        }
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
        public let maskedEmail: String?
        /// Server wall-clock (`data.systemTime`, `yyyy-MM-dd HH:mm:ss`, fixed Asia/Shanghai),
        /// captured with `receivedAt` so callers can estimate the clock offset.
        public let serverTime: Date?
        public let receivedAt: Date

        /// `server − local` in seconds, rounded to whole seconds (TOTP steps are integral).
        public var clockOffset: TimeInterval? { serverTime.map { $0.timeIntervalSince(receivedAt).rounded() } }
    }

    /// Server wall-clock from the page's own endpoint (public reAuth.js: `contextPath + "/systemTime"`,
    /// `data.systemTime`). Uses the same session as the challenge. The offset is estimated from the
    /// request's start/end midpoint so network latency is centred out.
    public func fetchServerTime(for challenge: AuthServerReAuthChallenge, using session: URLSession) async throws -> (serverTime: Date, receivedAt: Date) {
        let request = try Self.formRequest(path: "/authserver/systemTime", fields: [:], referer: Self.viewURL(challenge), ajax: true)
        let started = Date()
        let (data, response) = try await session.data(for: request, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host))
        let finished = Date()
        let http = try AuthServerLoginService.http(response)
        guard http.url?.scheme == "https", http.url?.host == Self.host, http.url?.path == "/authserver/systemTime",
              (http.url?.port ?? 443) == 443, data.count < 100_000,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AuthServerLoginError.invalidResponse }
        let text = (object["systemTime"] as? String) ?? ((object["data"] as? [String: Any])?["systemTime"] as? String)
        guard let serverTime = Self.parseServerTime(text, now: finished) else { throw AuthServerLoginError.invalidResponse }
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
    public func switchMethod(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge,
                             using session: URLSession,
                             sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerReAuthMethod {
        try await switchMethodDetailed(method, for: challenge, using: session, sessionDiagnostics: sessionDiagnostics).method
    }

    /// Same as `switchMethod` but also returns the OTP binding state when switching to OTP.
    public func switchMethodDetailed(_ method: AuthServerReAuthMethod, for challenge: AuthServerReAuthChallenge,
                                     using session: URLSession,
                                     sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> (method: AuthServerReAuthMethod, otpBinding: OTPBindingState?) {
        guard method.isSupported else { throw AuthServerReAuthError.methodNotSupported(method) }
        guard challenge.availableMethods.contains(method) else { throw AuthServerReAuthError.methodUnavailable(method) }
        let request = try Self.formRequest(path: Self.switchPath,
            fields: ["isMultifactor": challenge.isMultifactor ? "true" : "false",
                     "reAuthType": method.rawValue, "service": challenge.service.absoluteString],
            referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await session.data(for: request, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let http = try AuthServerLoginService.http(response)
        guard http.url?.host == Self.host, http.url?.path == Self.switchPath, data.count < 1_000_000 else {
            throw AuthServerLoginError.invalidResponse
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let code = object["code"] else {
            throw AuthServerLoginError.invalidResponse
        }
        let codeText = (code as? NSNumber).map { "\($0)" } ?? (code as? String)
        guard codeText == "1" else {
            let message = (object["message"] as? String) ?? ""
            if message.contains("过期") || message.contains("失效") || message.contains("超时") {
                throw AuthServerReAuthError.challengeExpired
            }
            throw AuthServerLoginError.loginNotCompleted
        }
        let inner = object["data"] as? [String: Any]
        guard let inner,
              let selected = (inner["reAuthType"] as? String) ?? (inner["reAuthType"] as? NSNumber).map({ "\($0)" }),
              !selected.isEmpty else {
            throw AuthServerLoginError.loginNotCompleted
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

    public enum OTPVerificationChannel: String, Sendable, Equatable { case phone = "phone", email = "email" }

    /// Where an OTP-binding code goes. `phone` is the page's default when both exist.
    public struct OTPBindingOptions: Sendable, Equatable {
        public let phoneAvailable: Bool
        public let emailAvailable: Bool
        public let maskedPhone: String?
        public let maskedEmail: String?
    }

    public struct OTPBindingCodeReceipt: Sendable, Equatable {
        public let resendAfterSeconds: Int?
    }

    public enum OTPBindingError: Error, Sendable, Equatable, LocalizedError {
        case noVerificationChannel
        /// `sendFailed(code)`: the school answered with a non-success `errCode` (digits only).
        case sendFailed(String)
        /// The answer was not a recognisable binding response (HTTP status, redirect to another
        /// path, or a body without a numeric `errCode`). Carries the HTTP status for diagnosis.
        case malformedResponse(httpStatus: Int)
        case codeRejected
        case tokenFailed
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
        try Task.checkCancellation()
        let request = try Self.formRequest(path: Self.otpSendPath, fields: ["showPhoneOrEmail": channel.rawValue],
                                           referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await session.data(for: request, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let http = try AuthServerLoginService.http(response)
        let finalised = http.url?.scheme == "https" && http.url?.host == Self.host && http.url?.path == Self.otpSendPath
            && (http.url?.port ?? 443) == 443 && data.count < 1_000_000
        guard finalised else { throw OTPBindingError.malformedResponse(httpStatus: http.statusCode) }
        return try Self.parseOTPBindingSendResponse(data, httpStatus: http.statusCode)
    }

    static func parseOTPBindingSendResponse(_ data: Data, httpStatus: Int = 200) throws -> OTPBindingCodeReceipt {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = otpBindingStatusCode(object["errCode"]) else { throw OTPBindingError.malformedResponse(httpStatus: httpStatus) }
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
        guard !code.isEmpty, code.count <= 20 else { throw AuthServerLoginError.invalidInput }
        try Task.checkCancellation()
        try stillValid()
        let check = try Self.formRequest(path: Self.otpCheckPath, fields: ["checkPhoneCode": code, "showPhoneOrEmail": channel.rawValue],
                                         referer: Self.viewURL(challenge), ajax: true)
        let (checkData, checkResponse) = try await session.data(for: check, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let checkHTTP = try AuthServerLoginService.http(checkResponse)
        guard checkHTTP.url?.scheme == "https", checkHTTP.url?.host == Self.host, checkHTTP.url?.path == Self.otpCheckPath,
              (checkHTTP.url?.port ?? 443) == 443, checkData.count < 1_000_000,
              let checkObject = try? JSONSerialization.jsonObject(with: checkData) as? [String: Any],
              let errCode = Self.otpBindingStatusCode(checkObject["errCode"]) else { throw AuthServerLoginError.invalidResponse }
        guard errCode == 1, let sign = checkObject["data"] as? String, !sign.isEmpty, sign.utf8.count <= 4_096 else {
            throw OTPBindingError.codeRejected
        }
        // Do not issue a QR for a verification the caller no longer wants.
        try Task.checkCancellation()
        try stillValid()
        let token = try Self.formRequest(path: Self.otpTokenPath, fields: ["otpSign": sign],
                                         referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await session.data(for: token, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        let http = try AuthServerLoginService.http(response)
        guard http.url?.scheme == "https", http.url?.host == Self.host, http.url?.path == Self.otpTokenPath,
              (http.url?.port ?? 443) == 443, data.count < 4_000_000,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = Self.otpBindingStatusCode(object["code"]) else { throw AuthServerLoginError.invalidResponse }
        guard code == 1, let inner = object["data"] as? [String: Any],
              let otpURL = inner["otpUrl"] as? String, !otpURL.isEmpty else {
            throw OTPBindingError.tokenFailed
        }
        // The page sets `src="data:image/jpeg;base64,"+otpUrl`; otpUrl is the bare base64 payload.
        let jpeg = otpURL.hasPrefix("data:") ? otpURL : "data:image/jpeg;base64," + otpURL
        guard let image = Data(base64Encoded: jpeg.components(separatedBy: ",").last ?? ""), image.count <= 4_000_000 else {
            throw AuthServerLoginError.invalidResponse
        }
        return image
    }

    // MARK: - Submit

    /// Submits the SMS code. `.verified` requires the follow-up CAS navigation to land on the
    /// service; the JSON answer alone is never enough. `reAuth_failed` means wrong code and the
    /// challenge stays usable; `reAuth_unauthorized` means the challenge is gone.
    public func submit(_ code: String, for challenge: AuthServerReAuthChallenge, using session: URLSession,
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
        var fields = Self.submitFields(for: challenge)
        if challenge.currentMethod == .otp { fields["otpCode"] = code } else { fields["dynamicCode"] = code }
        let request = try Self.formRequest(path: Self.submitPath, fields: fields, referer: Self.viewURL(challenge), ajax: true)
        let (data, response) = try await session.data(for: request, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        let http = try AuthServerLoginService.http(response)
        guard http.url?.host == Self.host, http.url?.path == Self.submitPath, data.count < 1_000_000 else {
            throw AuthServerLoginError.invalidResponse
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
                try await continueLogin(challenge: challenge, using: session, sessionDiagnostics: sessionDiagnostics)
            } catch AuthServerReAuthError.challengeExpired {
                throw AuthServerReAuthError.rejected(rejection)
            } catch AuthServerLoginError.loginNotCompleted {
                throw AuthServerReAuthError.rejected(rejection)
            }
            return .verified
        }
    }

    /// The `code` of a reAuthSubmit answer. Empty or malformed JSON is `invalidResponse`, never
    /// acceptance and never a reason to attempt the CAS follow-up.
    static func submitAnswerCode(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = object["code"] as? String, !code.isEmpty else {
            throw AuthServerLoginError.invalidResponse
        }
        return code
    }

    static func submitFields(for challenge: AuthServerReAuthChallenge) -> [String: String] {
        ["service": challenge.service.absoluteString, "reAuthType": challenge.currentMethod.rawValue,
         "isMultifactor": challenge.isMultifactor ? "true" : "false", "password": "", "dynamicCode": "",
         "uuid": "", "answer1": "", "answer2": "", "otpCode": ""]
    }

    /// The official page navigates to `/authserver/login?service=<service>` after acceptance.
    /// CAS then redirects to the service with a ticket; only landing on the service counts.
    public func continueLogin(challenge: AuthServerReAuthChallenge, using session: URLSession,
                              sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws {
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: challenge.service.absoluteString)]
        guard let url = components.url else { throw AuthServerLoginError.invalidInput }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: false, referer: Self.viewURL(challenge))
        let (data, response) = try await session.data(for: request, delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        if try await AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: data, response: response, service: challenge.service, using: session
        ) { return }
        let http = try AuthServerLoginService.http(response)
        guard let final = http.url else { throw AuthServerLoginError.invalidResponse }
        try AuthServerNavigation.checkGateway(data: data, url: final)
        if Self.isView(final) { throw AuthServerReAuthError.challengeExpired }
        guard final.scheme == "https", final.host == challenge.service.host,
              (final.port ?? 443) == (challenge.service.port ?? 443) else {
            throw AuthServerLoginError.loginNotCompleted
        }
        try AuthServerNavigation.checkServiceLanding(data: data, url: final)
    }

    // MARK: - Request helpers

    static func viewURL(_ challenge: AuthServerReAuthChallenge) -> URL {
        var components = URLComponents(string: "https://auth.wust.edu.cn" + viewPath)!
        components.queryItems = [URLQueryItem(name: "isMultifactor", value: challenge.isMultifactor ? "true" : "false"),
                                 URLQueryItem(name: "service", value: challenge.service.absoluteString)]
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
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue >= 0 ? number.intValue : nil
        }
        return (value as? String).flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}

extension AuthServerReAuthRejection {
    /// Only short identifier-like codes are surfaced; never free text from the server.
    static func safeCode(_ code: String) -> String {
        code.range(of: #"\A[A-Za-z0-9_]{1,32}\z"#, options: .regularExpression) != nil ? code : "UNKNOWN"
    }
}
