import Foundation

/// 登录流程中的响应、跳转和 Cookie 适用范围记录。
public struct LoginSessionDiagnostic: Sendable {
    /// 登录流程中产生本条诊断的步骤。
    public enum Stage: String, Sendable {
        /// 认证服务返回重定向。
        case authenticationRedirect
        /// 收到认证服务响应。
        case authenticationResponse
        /// 收到认证服务设置的凭据。
        case receivedCookies
        /// 已将凭据复制到目标会话。
        case copiedCookies
        /// 验证前读取会话凭据。
        case cookieReadBeforeValidation
        /// 验证后读取会话凭据。
        case cookieReadAfterValidation
        /// 开始检查会话是否可用。
        case sessionCheckRequest
        /// 收到会话检查结果。
        case sessionCheckResponse
        /// 发起学籍查询。
        case studentInfoRequest
        /// 收到学籍查询结果。
        case studentInfoResponse
        /// 收到班车门户单点登录响应。
        case shuttlePortalSSOResponse
        /// 收到班车门户的个人资料响应。
        case shuttlePortalProfileResponse
        /// 收到班车门户的卡信息响应。
        case shuttlePortalCardResponse
    }

    /// 当前操作所处的阶段。
    public let stage: Stage
    /// 本次响应的 HTTP 状态码，尚未收到响应时为空。
    public let statusCode: Int?
    /// 请求地址使用的协议。
    public let scheme: String?
    /// 服务主机名。
    public let host: String?
    /// 请求或作用域的路径。
    public let path: String?
    /// Cookie 的作用域和有效性信息，不包含其值。
    public struct CookieScope: Sendable {
        /// 当前作用域的域名。
        public let domain: String
        /// 请求或作用域的路径。
        public let path: String
        /// 是否仅允许在安全连接上传输。
        public let secure: Bool
        /// 服务是否标记为过期。
        public let expired: Bool
        /// 当前域名是否允许用于学籍请求。
        public let domainPermittedForStudentInfo: Bool
        /// 当前作用域能否匹配学籍请求。
        public let appliesToStudentInfo: Bool
    }

    /// 会话中已保存的 Cookie 作用域，不含值。
    public let storedCookieScopes: [CookieScope]
    /// 本次响应所设置的 Cookie 作用域，不含值。
    public let responseCookieScopes: [CookieScope]
    /// 响应中是否出现 Set-Cookie 头。
    public let setCookieHeaderPresent: Bool
    /// 会话配置的 Cookie 接收策略。
    public let cookieAcceptPolicy: String?
    /// 底层存储的 Cookie 接收策略。
    public let storageAcceptPolicy: UInt?
    /// 是否允许网络会话自动处理 Cookie。
    public let httpShouldSetCookies: Bool?
    /// 重定向目标使用的协议。
    public let redirectScheme: String?
    /// 重定向目标的主机名。
    public let redirectHost: String?
    /// 重定向目标的路径。
    public let redirectPath: String?
    /// 页面脚本跳转的目标主机。
    public let scriptNavigationHost: String?
    /// 页面脚本跳转的目标路径。
    public let scriptNavigationPath: String?
    /// 响应中是否存在脚本跳转。
    public let containsScriptNavigation: Bool?
    /// 当前会话中的 Cookie 数量，不包含值。
    public let cookieCount: Int
    /// 可用于学籍查询的 Cookie 数量。
    public let studentInfoCookieCount: Int
    /// 学籍请求是否携带可用 Cookie。
    public var hasStudentInfoCookie: Bool { studentInfoCookieCount > 0 }

    static let studentInfoURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx")!

    static func isUndergraduateDomain(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
        return ["bkjx.wust.edu.cn", "wust.edu.cn"].contains(domain.lowercased())
    }

    // URL path parameters can carry session IDs even without a query string.
    // Apply the same cut-off to HTTP, script and cookie paths, including encoded separators.
    private static func diagnosticPath(_ path: String) -> String {
        String(path.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-*~".contains($0)) })
    }

    private static func diagnosticPath(_ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false).map { diagnosticPath($0.percentEncodedPath) }
    }

    static func scope(_ cookie: HTTPCookie) -> CookieScope {
        let host = studentInfoURL.host!
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let domainMatches = isUndergraduateDomain(cookie) && (host == domain || host.hasSuffix("." + domain))
        let path = cookie.path
        let targetPath = studentInfoURL.path
        let pathMatches = targetPath == path || (targetPath.hasPrefix(path) && (path.hasSuffix("/") || targetPath.dropFirst(path.count).first == "/"))
        let expired = cookie.expiresDate.map { $0 <= Date() } ?? false
        return CookieScope(domain: cookie.domain, path: diagnosticPath(path), secure: cookie.isSecure, expired: expired,
                           domainPermittedForStudentInfo: domainMatches, appliesToStudentInfo: domainMatches && pathMatches && !expired)
    }

    static func record(_ stage: Stage, using session: URLSession, url: URL? = nil,
                       response: URLResponse? = nil, redirectURL: URL? = nil, body: Data? = nil,
                       diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) {
        guard let diagnostics else { return }
        let storage = session.configuration.httpCookieStorage
        let policy: String
        switch session.configuration.httpCookieAcceptPolicy {
        case .always: policy = "always"
        case .never: policy = "never"
        case .onlyFromMainDocumentDomain: policy = "onlyFromMainDocumentDomain"
        @unknown default: policy = "unknown"
        }
        emit(stage, cookies: storage?.cookies ?? [], applicableCount: storage?.cookies(for: studentInfoURL)?.count ?? 0,
             url: response?.url ?? url, response: response as? HTTPURLResponse, redirectURL: redirectURL,
             body: body, policy: policy, storagePolicy: storage?.cookieAcceptPolicy.rawValue, shouldSetCookies: session.configuration.httpShouldSetCookies,
             diagnostics: diagnostics)
    }

    static func record(_ stage: Stage, cookies: [HTTPCookie], url: URL? = nil, status: Int? = nil,
                       diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) {
        guard let diagnostics else { return }
        emit(stage, cookies: cookies, applicableCount: cookies.filter { scope($0).appliesToStudentInfo }.count,
             url: url, response: nil, status: status, diagnostics: diagnostics)
    }

    private static func emit(_ stage: Stage, cookies: [HTTPCookie], applicableCount: Int,
                             url: URL?, response: HTTPURLResponse?, status: Int? = nil,
                             redirectURL: URL? = nil, body: Data? = nil, policy: String? = nil,
                             storagePolicy: UInt? = nil, shouldSetCookies: Bool? = nil,
                             diagnostics: @Sendable (LoginSessionDiagnostic) -> Void) {
        var headers: [String: String] = [:]
        for (key, value) in response?.allHeaderFields ?? [:] {
            if let key = key as? String { headers[key] = String(describing: value) }
        }
        let responseCookies = response.flatMap { response in
            response.url.map { HTTPCookie.cookies(withResponseHeaderFields: headers, for: $0) }
        } ?? []
        let navigation = body.map { data in
            guard data.count <= 12_000_000, let html = String(data: data, encoding: .utf8)?.lowercased() else { return false }
            return html.contains("<script") && (html.contains("location.href") || html.contains("location.replace") || html.contains("window.location"))
        }
        let scriptTarget = body.flatMap { AuthServerNavigation.targets(in: $0, relativeTo: url).first }
        diagnostics(LoginSessionDiagnostic(stage: stage, statusCode: response?.statusCode ?? status,
            scheme: url?.scheme, host: url?.host, path: url.flatMap(diagnosticPath),
            storedCookieScopes: cookies.map(scope), responseCookieScopes: responseCookies.map(scope),
            setCookieHeaderPresent: headers.keys.contains { $0.lowercased() == "set-cookie" },
            cookieAcceptPolicy: policy, storageAcceptPolicy: storagePolicy, httpShouldSetCookies: shouldSetCookies,
            redirectScheme: redirectURL?.scheme, redirectHost: redirectURL?.host,
            redirectPath: redirectURL.flatMap(diagnosticPath),
            scriptNavigationHost: scriptTarget?.host,
            scriptNavigationPath: scriptTarget.map { diagnosticPath($0.path) },
            containsScriptNavigation: navigation,
            cookieCount: cookies.count, studentInfoCookieCount: applicableCount))
    }

}
