import Foundation

/// 从校园登录进入本科教务系统时的跳转和会话错误。
public enum UndergraduateAuthServiceError: Error, Equatable, Sendable, LocalizedError {
    /// 教务请求地址无效。
    case invalidURL
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 校验前没有适用于学生信息页的教务 Cookie。
    case cookieMissing
    /// 教务会话响应无法按 UTF-8 解码。
    case invalidEncoding //UTF-8解码失败
    /// 教务会话校验未通过，需要重新登录。
    case invalidSession // Explicit teaching-to-CAS navigation.
    /// 教务系统提示服务正在维护或已停用。
    case systemUnavailable //"禁用"
    /// 教务系统提示学生记录不存在。
    case studentRecordNotFound //"不存在"
    /// 教务系统返回服务异常页面。
    case remoteSystemError //"500"
    /// 当前会话没有可用的 Cookie 容器。
    case cookieStorageUnavailable
    /// 导入来源中没有教务域 Cookie，无法确认教务会话已建立。
    case teachingCookieNotReceived
    /// 收到的教务 Cookie 已过期或路径不适用于学生信息页。
    case teachingCookieScopeMismatch
    /// 来源中存在可用教务 Cookie，但复制后的会话中没有。
    case cookieCopyFailed
    /// 教务 Cookie 在会话校验后已不可用。
    case cookieLostDuringValidation
    /// 教务会话校验跳离预期页面，需要重新登录。
    case sessionRedirected

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidURL: "教务请求地址无效。"
        case .unexpectedStatusCode(let status): "教务会话校验返回 HTTP \(status)。"
        case .cookieMissing: "校验前没有适用于学生信息页的教务 Cookie。"
        case .invalidEncoding: "教务会话响应无法按 UTF-8 解码。"
        case .invalidSession: "教务会话校验未通过，需要重新登录。"
        case .systemUnavailable: "教务系统提示服务正在维护或已停用。"
        case .studentRecordNotFound: "教务系统提示学生记录不存在。"
        case .remoteSystemError: "教务系统返回服务异常页面。"
        case .cookieStorageUnavailable: "当前会话没有可用的 Cookie 容器。"
        case .teachingCookieNotReceived: "导入来源中没有教务域 Cookie，无法确认教务会话已建立。"
        case .teachingCookieScopeMismatch: "收到的教务 Cookie 已过期或路径不适用于学生信息页。"
        case .cookieCopyFailed: "来源中存在可用教务 Cookie，但复制后的会话中没有。"
        case .cookieLostDuringValidation: "教务 Cookie 在会话校验后已不可用。"
        case .sessionRedirected: "教务会话校验跳离预期页面，需要重新登录。"
        }
    }

}

/// 使用现有校园身份建立本科教务会话。
public struct UndergraduateAuthService: Sendable {

    /// 创建用于校验本科教务登录状态的服务。
    public init() {}

    func importSessionCookies(
        _ cookies: [HTTPCookie],
        into session: URLSession,
        diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?
    ) throws {
        LoginSessionDiagnostic.record(.receivedCookies, cookies: cookies, diagnostics: diagnostics)
        let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx")!
        let undergraduateCookies = cookies.filter(LoginSessionDiagnostic.isUndergraduateDomain)
        guard let storage = session.configuration.httpCookieStorage else {
            throw UndergraduateAuthServiceError.cookieStorageUnavailable
        }
        storage.setCookies(undergraduateCookies, for: url, mainDocumentURL: url)
        for cookie in cookies {
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            if ["auth.wust.edu.cn", "wust.edu.cn", "portal.wust.edu.cn", "portaltest.wust.edu.cn", "libsys.wust.edu.cn", "xg.wust.edu.cn"].contains(domain.lowercased()) {
                storage.setCookie(cookie)
            }
        }

        LoginSessionDiagnostic.record(.copiedCookies, using: session, diagnostics: diagnostics)
    }

    func requireImportedTeachingCookie(
        _ cookies: [HTTPCookie],
        in session: URLSession,
        diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?
    ) throws {
        let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx")!
        let undergraduateCookies = cookies.filter(LoginSessionDiagnostic.isUndergraduateDomain)
        guard let storage = session.configuration.httpCookieStorage else {
            throw UndergraduateAuthServiceError.cookieStorageUnavailable
        }
        if storage.cookies(for: url)?.isEmpty != false {
            LoginSessionDiagnostic.record(.cookieReadBeforeValidation, using: session, diagnostics: diagnostics)
            if undergraduateCookies.isEmpty { throw UndergraduateAuthServiceError.teachingCookieNotReceived }
            if !undergraduateCookies.contains(where: { LoginSessionDiagnostic.scope($0).appliesToStudentInfo }) {
                throw UndergraduateAuthServiceError.teachingCookieScopeMismatch
            }
            throw UndergraduateAuthServiceError.cookieCopyFailed
        }
    }

    func establishSession(using session: URLSession, userAgent: String? = nil) async throws {
        guard try await exchangeTeachingTicket(using: session, userAgent: userAgent) else {
            throw UndergraduateAuthServiceError.sessionRedirected
        }
    }

    /// False is reserved for the login form on the original CAS URL. A redirect
    /// or outage at the teaching service cannot establish that CAS has expired.
    func exchangeTeachingTicket(using session: URLSession, userAgent: String?) async throws -> Bool {
        let service = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: service.absoluteString)]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent ?? AuthServerRequestHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await AuthServerLoginService.load(request, using: session,
            delegate: AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", service: service))
        try AuthServerNavigation.checkGateway(data: data, url: response.url)
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            throw WUSTOperation.teaching.issue(.unexpectedContent, "http")
        }
        guard url == request.url || AuthServerNavigation.reachedService(service, at: url) else {
            throw UndergraduateAuthServiceError.sessionRedirected
        }
        guard http.statusCode == 200 else {
            throw UndergraduateAuthServiceError.unexpectedStatusCode(http.statusCode)
        }
        if url == request.url {
            guard case .form = try AuthServerNavigation.loginPage(in: data) else {
                throw WUSTOperation.teaching.issue(.unexpectedContent, "loginPage")
            }
            return false
        }
        try AuthServerNavigation.checkServiceLanding(data: data, url: url)
        return true
    }

    private func validateSession(using session: URLSession, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) async throws {
        guard let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/framework/blankPage.jsp") else {
            throw UndergraduateAuthServiceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData

        LoginSessionDiagnostic.record(.sessionCheckRequest, using: session, url: url, diagnostics: diagnostics)
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session)
        LoginSessionDiagnostic.record(.sessionCheckResponse, using: session, response: response, body: data, diagnostics: diagnostics)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw WUSTOperation.teaching.issue(.unexpectedContent, "http")
        }
        guard httpResponse.statusCode == 200 else {
            throw UndergraduateAuthServiceError.unexpectedStatusCode(httpResponse.statusCode)
        }

        try AuthServerNavigation.checkGateway(data: data, url: httpResponse.url)
        do { try ParsingDiagnostics.inspectPage(data) }
        catch WUSTFailureReason.maintenance { throw UndergraduateAuthServiceError.systemUnavailable }
        catch WUSTFailureReason.http(500) { throw UndergraduateAuthServiceError.remoteSystemError }
        guard let finalURL = httpResponse.url, HTTPRedirectPolicy.validate(.sameResource, from: url, to: finalURL) else {
            if let destination = httpResponse.url, AuthServerNavigation.target(for: destination)?.requiresLogin == true {
                throw UndergraduateAuthServiceError.sessionRedirected
            }
            throw WUSTOperation.teaching.issue(.redirect, "sessionPage")
        }

        // This endpoint alone uses a blank document as success. A script, a number in
        // a URL, or an unrelated redirect cannot prove the teaching cookie has expired.
        if ParsingDiagnostics.shape(data) == .blank { return }
        guard let html = String(data: data, encoding: .utf8) else {
            throw UndergraduateAuthServiceError.invalidEncoding
        }
        let message = html.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty { return }
        if message.contains("禁用") || ["系统维护", "服务维护", "维护中"].contains(message) {
            throw UndergraduateAuthServiceError.systemUnavailable
        }
        if message.contains("不存在") { throw UndergraduateAuthServiceError.studentRecordNotFound }
        if message == "500" { throw UndergraduateAuthServiceError.remoteSystemError }
        if let target = AuthServerNavigation.teachingAuthenticationTarget(data: data, url: finalURL) {
            if target.requiresUserVerification { throw AuthServerLoginError.gatewayVerificationRequired }
            throw UndergraduateAuthServiceError.invalidSession
        }
        throw WUSTOperation.teaching.issue(.unexpectedContent, "sessionPage")

    }

    func readCookie(using session: URLSession) throws -> String {
        guard let studentInfoURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx") else {
            throw UndergraduateAuthServiceError.invalidURL
        }

        guard let storage = session.configuration.httpCookieStorage else {
            throw UndergraduateAuthServiceError.cookieStorageUnavailable
        }
        guard let studentInfoCookies = storage.cookies(for: studentInfoURL), !studentInfoCookies.isEmpty else {
            throw UndergraduateAuthServiceError.cookieMissing
        }

        let headers = HTTPCookie.requestHeaderFields(with: studentInfoCookies)
        guard let cookie = headers["Cookie"], !cookie.isEmpty else {
            throw UndergraduateAuthServiceError.cookieMissing
        }
        return cookie
    }

    /// 读取指定会话当前的教务 Cookie。返回值不能作为长期有效的登录证明。
    public func currentSessionCookie(
        using session: URLSession,
        diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil
    ) async throws -> String {
        do { return try await currentSessionCookieCore(using: session, diagnostics: diagnostics) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func currentSessionCookieCore(
        using session: URLSession,
        diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil
    ) async throws -> String {
        LoginSessionDiagnostic.record(.cookieReadBeforeValidation, using: session, diagnostics: diagnostics)
        _ = try readCookie(using: session)
        try await validateSession(using: session, diagnostics: diagnostics)
        LoginSessionDiagnostic.record(.cookieReadAfterValidation, using: session, diagnostics: diagnostics)
        do { return try readCookie(using: session) }
        catch UndergraduateAuthServiceError.cookieMissing {
            throw UndergraduateAuthServiceError.cookieLostDuringValidation
        }
    }
}
