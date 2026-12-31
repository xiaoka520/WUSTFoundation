import Foundation
import SwiftSoup

/// 统一登录时的输入、校验、响应和会话错误。
public enum AuthServerLoginError: Error, Sendable, Equatable, LocalizedError {
    /// 登录参数无效。
    case invalidInput
    /// 学校登录表单不符合预期，请使用官方网页登录。
    case invalidForm
    /// 登录响应中未通过校验的地址、字段或页面结构。
    public enum ResponseFailure: Sendable, Equatable {
        /// 学校认证请求返回了非预期的站点。
        case unexpectedHost
        /// 学校认证响应超过大小限制。
        case responseTooLarge
        /// 学校认证页面无法按 UTF-8 解码。
        case invalidEncoding
        /// 学校认证服务未返回 HTTP 响应。
        case nonHTTPResponse
        /// 学校认证响应缺少页面地址。
        case missingURL
        /// 无法读取学校认证服务器的时间。
        case invalidServerTime
        /// 无法确认二次验证方式是否切换成功。
        case invalidMethodResponse
    }
    /// 服务响应无法用于当前操作，关联值说明原因。
    case responseFailure(ResponseFailure)
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// The server returned to its authentication UI (rejected credentials or another verification step).
    case loginNotCompleted
    /// The service returned a navigation to authentication; ticket acceptance is unconfirmed.
    case teachingSessionNotEstablished
    /// The response requests the official aTrust verification step. Offer visible official web login.
    case gatewayVerificationRequired
    /// 学校未确认短信发送，请稍后重试或使用官方网页登录。
    case smsCodeRejected(String)
    /// The server demands secondary verification (e.g. off-campus MFA) after a correct
    /// password. The challenge is only usable inside the session that produced it; use the
    /// client's `sendReAuthSMSCode` / `submitReAuthCode` to finish it.
    case reAuthRequired(AuthServerReAuthChallenge)

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidInput: "登录参数无效。"
        case .invalidForm: "学校登录表单不符合预期，请使用官方网页登录。"
        case .responseFailure(let reason):
            switch reason {
            case .unexpectedHost: "学校认证请求返回了非预期的站点。"
            case .responseTooLarge: "学校认证响应超过大小限制。"
            case .invalidEncoding: "学校认证页面无法按 UTF-8 解码。"
            case .nonHTTPResponse: "学校认证服务未返回 HTTP 响应。"
            case .missingURL: "学校认证响应缺少页面地址。"
            case .invalidServerTime: "无法读取学校认证服务器的时间。"
            case .invalidMethodResponse: "无法确认二次验证方式是否切换成功。"
            }
        case .unexpectedStatusCode(let status): "学校认证返回 HTTP \(status)。"
        case .loginNotCompleted: "学校认证尚未完成，可能需要额外验证。"
        case .teachingSessionNotEstablished: "教务页面要求返回认证，尚未确认教务会话已建立。"
        case .gatewayVerificationRequired: "学校要求完成 aTrust 验证，请使用官方网页登录。"
        case .smsCodeRejected: "学校未确认短信发送，请稍后重试或使用官方网页登录。"
        case .reAuthRequired: "学校要求完成二次验证（短信验证码）。"
        }
    }

}

/// Internal, single-use through WUSTLoginClient; no password is kept during preparation.
struct AuthServerLoginPreparation: Sendable {
    let loginURL: URL
    let service: URL
    let html: String?
    let captcha: PreparedSliderCaptcha?
    let createdAt: Date

    // A local cache policy, not a claim about the server's challenge lifetime.
    func isFresh(now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return age >= 0 && age < 30
    }
}

/// Password login for the new CAS form, including native slider verification.
/// Successful submission is still followed by business-session and account validation in WUSTLoginClient.
public struct AuthServerLoginService: Sendable {
    /// 创建统一认证服务。后续请求需使用同一账号的会话。
    public init() {}

    /// 在指定的认证会话中提交一次登录流程。业务页面应优先复用已有的 WUSTLoginClient。
    public func login(username: String, password: String,
                      service: URL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!,
                      using session: URLSession, maxSliderAttempts: Int = 3,
                      diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws {
        do { return try await loginCore(username: username, password: password, service: service, using: session, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func loginCore(username: String, password: String,
                      service: URL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!,
                      using session: URLSession, maxSliderAttempts: Int = 3,
                      diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)? = nil) async throws {
        guard (1...5).contains(maxSliderAttempts) else { throw SliderCaptchaError.invalidAttempts }
        guard !username.isEmpty, !password.isEmpty,
              service.scheme == "https", service.host != nil else { throw AuthServerLoginError.invalidInput }
        let preparation = try await prepare(service: service, using: session, diagnostics: diagnostics)
        if case .reAuthRequired(let challenge) = try await login(username: username, password: password, preparation: preparation,
                                                                   using: session, maxSliderAttempts: maxSliderAttempts, diagnostics: diagnostics) {
            throw AuthServerLoginError.reAuthRequired(challenge)
        }
    }

    func prepare(service: URL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!,
                 using session: URLSession,
                 prepareAutomaticCaptcha: Bool = true,
                 sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
                 diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?) async throws -> AuthServerLoginPreparation {
        guard service.scheme == "https", service.host != nil else { throw AuthServerLoginError.invalidInput }
        let createdAt = Date()
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: AuthServerNavigation.serviceIdentifier(for: service))]
        guard let loginURL = components.url else { throw AuthServerLoginError.invalidInput }
        diagnostics?(.phase(.session))
        diagnostics?(.request(endpoint: "login", cookieCount: session.configuration.httpCookieStorage?.cookies?.count ?? 0))
        var initialRequest = URLRequest(url: loginURL)
        AuthServerRequestHeaders.apply(to: &initialRequest, ajax: false)
        diagnostics?(.requestProfile(name: "Safari-compatible/18.0"))
        let (data, response) = try await Self.load(initialRequest, using: session, delegate: AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: service, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        let initial = try Self.http(response)
        diagnostics?(.httpResponse(endpoint: "login", status: initial.statusCode,
                                   expectedHost: initial.url?.host == loginURL.host,
                                   cookieCount: session.configuration.httpCookieStorage?.cookies?.count ?? 0))
        try AuthServerNavigation.checkGateway(data: data, url: initial.url)
        if AuthServerNavigation.reachedService(service, at: initial.url) {
            try AuthServerNavigation.checkServiceLanding(data: data, url: initial.url!)
            return AuthServerLoginPreparation(loginURL: loginURL, service: service,
                                               html: nil, captcha: nil, createdAt: createdAt)
        }
        guard initial.url?.host == loginURL.host else { throw AuthServerLoginError.responseFailure(.unexpectedHost) }
        try ParsingDiagnostics.validate(data, expecting: .html)
        let html = try Self.decodePage(data)
        _ = try Self.passwordForm(html: html, loginURL: loginURL)
        let captcha = prepareAutomaticCaptcha
            ? try await AuthServerCaptchaService(referer: loginURL).prepare(using: session, diagnostics: diagnostics) : nil
        return AuthServerLoginPreparation(loginURL: loginURL, service: service,
                                           html: html, captcha: captcha, createdAt: createdAt)
    }

    /// Submits the password. `.completed` means the service landing was reached; `.reAuthRequired`
    /// means the server navigated to its secondary-verification view and the same session must
    /// stay alive to finish it. The public Void `login` throws `AuthServerLoginError.reAuthRequired`
    /// instead so a challenge is never silently reported as success.
    func login(username: String, password: String, preparation: AuthServerLoginPreparation,
               using session: URLSession, maxSliderAttempts: Int,
               diagnostics: (@Sendable (SliderCaptchaDiagnostic) -> Void)?,
               sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerPasswordOutcome {
        guard (1...5).contains(maxSliderAttempts) else { throw SliderCaptchaError.invalidAttempts }
        guard !username.isEmpty, !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        try Task.checkCancellation()
        let value: AuthServerLoginPreparation
        if preparation.isFresh() { value = preparation }
        else { value = try await prepare(service: preparation.service, using: session, diagnostics: diagnostics) }
        guard let html = value.html else { return .completed }
        let submission = try Self.submission(html: html, loginURL: value.loginURL,
                                              username: username, password: password)
        _ = try await AuthServerCaptchaService(referer: value.loginURL).solveAndVerify(
            using: session, maxAttempts: maxSliderAttempts, prepared: value.captcha, diagnostics: diagnostics
        )
        try Task.checkCancellation()
        let (data, completedResponse) = try await Self.load(
            submission, using: session, delegate: AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: value.service, diagnostics: sessionDiagnostics)
        )
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: completedResponse, body: data, diagnostics: sessionDiagnostics)
        if try await AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: data, response: completedResponse, service: value.service, using: session
        ) { return .completed }
        return try AuthServerPasswordResponse.resolve(data: data, response: completedResponse, loginURL: value.loginURL, service: value.service)
    }

    func prepareManualLogin(service: URL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!,
                            using session: URLSession) async throws -> ManualAuthServerLoginPreparation {
        guard service.scheme == "https", service.host != nil else { throw AuthServerLoginError.invalidInput }
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: AuthServerNavigation.serviceIdentifier(for: service))]
        guard let loginURL = components.url else { throw AuthServerLoginError.invalidInput }
        var initialRequest = URLRequest(url: loginURL)
        AuthServerRequestHeaders.apply(to: &initialRequest, ajax: false)
        let (data, response) = try await Self.load(initialRequest, using: session,
            delegate: AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: service))
        let initial = try Self.http(response)
        try AuthServerNavigation.checkGateway(data: data, url: initial.url)
        if AuthServerNavigation.reachedService(service, at: initial.url) {
            try AuthServerNavigation.checkServiceLanding(data: data, url: initial.url!)
            return ManualAuthServerLoginPreparation(loginURL: loginURL, service: service,
                                               html: nil)
        }
        guard initial.url?.host == loginURL.host else { throw AuthServerLoginError.responseFailure(.unexpectedHost) }
        try ParsingDiagnostics.validate(data, expecting: .html)
        let html = try Self.decodePage(data)
        _ = try Self.passwordForm(html: html, loginURL: loginURL)
        return ManualAuthServerLoginPreparation(loginURL: loginURL, service: service, html: html)
    }

    /// Called only by a manual session after its real user gesture was accepted by the server.
    /// Returns `.reAuthRequired` when the server demands secondary verification.
    func submitManuallyVerifiedLogin(username: String, password: String,
                                      preparation: ManualAuthServerLoginPreparation,
                                      using session: URLSession,
                                      sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> AuthServerPasswordOutcome {
        guard !username.isEmpty, !password.isEmpty else { throw AuthServerLoginError.invalidInput }
        try Task.checkCancellation()
        guard let html = preparation.html else { return .completed }
        let request = try Self.submission(html: html, loginURL: preparation.loginURL, username: username, password: password)
        let (data, response) = try await Self.load(request, using: session,
            delegate: AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: preparation.service, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data, diagnostics: sessionDiagnostics)
        if try await AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: data, response: response, service: preparation.service, using: session
        ) { return .completed }
        return try AuthServerPasswordResponse.resolve(data: data, response: response, loginURL: preparation.loginURL, service: preparation.service)
    }

    static func load(
        _ request: URLRequest, using session: URLSession, limit: Int = 12_000_000,
        delegate: URLSessionTaskDelegate? = nil
    ) async throws -> (Data, URLResponse) {
        do {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try await HTTPTransport().bounded(request, limit: limit, using: session, delegate: delegate)
            if let http = result.1 as? HTTPURLResponse {
                let expectsJSON = request.url?.path == AuthServerReAuthService.submitPath || request.url?.path == AuthServerReAuthService.sendPath
                let actual = ParsingDiagnostics.shape(result.0)
                ParsingDiagnostics.trace?.report(start: start, status: http.statusCode, expected: expectsJSON ? .json : nil,
                                                 actual: actual, mime: http.mimeType)
                if http.statusCode == 200, actual == .html {
                    try ParsingDiagnostics.validate(result.0, expecting: expectsJSON ? .json : .html)
                }
            }
            return result
        } catch HTTPError.responseTooLarge {
            throw AuthServerLoginError.responseFailure(.responseTooLarge)
        }
    }

    static func submission(html: String, loginURL: URL, username: String, password: String) throws -> URLRequest {
        let form = try passwordForm(html: html, loginURL: loginURL)
        var fields = form.fields
        fields["username"] = username
        fields["password"] = try AuthServerEncryption.encrypt(Data(password.utf8), key: form.salt)
        fields["captcha"] = ""
        // passwordText is disabled by the official form before submission; never send plaintext.
        fields.removeValue(forKey: "passwordText")
        var query = URLComponents()
        query.queryItems = fields.keys.sorted().map { URLQueryItem(name: $0, value: fields[$0]) }
        guard let encoded = query.percentEncodedQuery else { throw AuthServerLoginError.invalidForm }
        var request = URLRequest(url: loginURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: false, referer: loginURL)
        request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(loginURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("https://auth.wust.edu.cn", forHTTPHeaderField: "Origin")
        request.httpBody = Data(encoded.replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }

    static func passwordForm(html: String, loginURL: URL) throws -> (salt: String, fields: [String: String]) {
        let document = try SwiftSoup.parse(html)
        guard let form = try document.getElementById("pwdFromId"),
              try form.attr("method").lowercased() == "post",
              let saltField = try form.select("input[id=pwdEncryptSalt]").first() else {
            throw AuthServerLoginError.invalidForm
        }
        let salt = try saltField.attr("value")
        guard [16, 24, 32].contains(salt.utf8.count) else { throw AuthServerLoginError.invalidForm }
        let action = try form.attr("action")
        guard let target = URL(string: action, relativeTo: loginURL)?.absoluteURL,
              target.scheme == "https", target.host == loginURL.host,
              target.port == loginURL.port, target.path == loginURL.path else {
            throw AuthServerLoginError.invalidForm
        }
        var fields: [String: String] = [:]
        for input in try form.select("input[type=hidden][name]") {
            fields[try input.attr("name")] = try input.attr("value")
        }
        guard let execution = fields["execution"], !execution.isEmpty,
              fields["_eventId"] == "submit" else { throw AuthServerLoginError.invalidForm }
        return (salt, fields)
    }

    static func decodePage(_ data: Data) throws -> String {
        guard data.count < 12_000_000 else { throw AuthServerLoginError.responseFailure(.responseTooLarge) }
        guard let html = String(data: ParsingDiagnostics.withoutByteOrderMarks(data), encoding: .utf8) else { throw AuthServerLoginError.responseFailure(.invalidEncoding) }
        return html
    }

    static func http(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw AuthServerLoginError.responseFailure(.nonHTTPResponse) }
        guard response.url != nil else { throw AuthServerLoginError.responseFailure(.missingURL) }
        guard response.statusCode == 200 else { throw AuthServerLoginError.unexpectedStatusCode(response.statusCode) }
        return response
    }
}

/// Bind each redirect chain to the original service. A form submission may become a GET,
/// but redirects must never replay its body or forward a ticket to an unrelated host.
final class AuthServerRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    let authenticationHost: String
    private let diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?
    private let followsRedirects: Bool
    private let service: URL?
    init(authenticationHost: String, service: URL? = nil, followsRedirects: Bool = true,
         diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) {
        self.authenticationHost = authenticationHost
        self.service = service
        self.followsRedirects = followsRedirects
        self.diagnostics = diagnostics
    }

    func permits(_ request: URLRequest, from origin: URL? = nil) -> Bool {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              request.httpMethod == "GET" || request.httpMethod == "HEAD",
              request.httpBody == nil, request.httpBodyStream == nil else { return false }
        if url.host == authenticationHost { return (url.port ?? 443) == 443 }
        if AuthServerNavigation.target(for: url)?.requiresGatewayVerification == true { return true }
        guard let service else { return false }
        if service == ChaoxingInbox.entry { return ChaoxingInbox.permitsRedirect(to: url) }
        guard AuthServerNavigation.reachedService(service, at: url) else { return false }
        // A callback may navigate inside its own site after consuming the ticket.
        return origin?.host == service.host || url.path == service.path
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        LoginSessionDiagnostic.record(.authenticationRedirect, using: session, response: response,
                                      redirectURL: request.url, diagnostics: diagnostics)
        let next = CampusShuttlePortal.secureCallbackRequest(request, from: response)
            ?? NoticeURL.secureCallbackRequest(request, from: response) ?? request
        completionHandler(followsRedirects && permits(next, from: response.url) ? next : nil)
    }
}
