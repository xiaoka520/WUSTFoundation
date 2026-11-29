import Foundation

public struct LoginSessionDiagnostic: Sendable {
    public enum Stage: String, Sendable {
        case authenticationRedirect
        case authenticationResponse
        case receivedCookies
        case copiedCookies
        case cookieReadBeforeValidation
        case cookieReadAfterValidation
        case sessionCheckRequest
        case sessionCheckResponse
        case studentInfoRequest
        case studentInfoResponse
    }

    public let stage: Stage
    public let statusCode: Int?
    public let host: String?
    public let path: String?
    public struct CookieScope: Sendable {
        public let domain: String
        public let path: String
        public let secure: Bool
        public let expired: Bool
        public let domainPermittedForStudentInfo: Bool
        public let appliesToStudentInfo: Bool
    }

    public let storedCookieScopes: [CookieScope]
    public let responseCookieScopes: [CookieScope]
    public let setCookieHeaderPresent: Bool
    public let cookieAcceptPolicy: String?
    public let storageAcceptPolicy: UInt?
    public let httpShouldSetCookies: Bool?
    public let redirectHost: String?
    public let redirectPath: String?
    public let scriptNavigationHost: String?
    public let scriptNavigationPath: String?
    public let containsScriptNavigation: Bool?
    /// First bytes of the response body, captured only when the body looks like a navigation
    /// page that the structured fields failed to describe (for example a script target outside
    /// the known hosts). Used to identify interception pages that mimic the teaching system.
    public let bodyPreview: String?
    public let cookieCount: Int
    public let studentInfoCookieCount: Int
    public var hasStudentInfoCookie: Bool { studentInfoCookieCount > 0 }

    static let studentInfoURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx")!

    static func isUndergraduateDomain(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
        return ["bkjx.wust.edu.cn", "wust.edu.cn"].contains(domain.lowercased())
    }

    private static func scope(_ cookie: HTTPCookie) -> CookieScope {
        let host = studentInfoURL.host!
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let domainMatches = isUndergraduateDomain(cookie) && (host == domain || host.hasSuffix("." + domain))
        let path = cookie.path
        let targetPath = studentInfoURL.path
        let pathMatches = targetPath == path || (targetPath.hasPrefix(path) && (path.hasSuffix("/") || targetPath.dropFirst(path.count).first == "/"))
        let expired = cookie.expiresDate.map { $0 <= Date() } ?? false
        return CookieScope(domain: cookie.domain, path: path, secure: cookie.isSecure, expired: expired,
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
        let scriptTarget = scriptNavigationTarget(body: body, relativeTo: url)
        let bodyPreview: String?
        if let navigation, navigation, scriptTarget == nil,
           let body, body.count <= 12_000_000, let html = String(data: body, encoding: .utf8) {
            // 只在有脚本导航但解析不出已知目标时，才截取正文前 300 字节，避免泄漏常规页面内容。
            bodyPreview = String(html.prefix(300))
        } else {
            bodyPreview = nil
        }
        diagnostics(LoginSessionDiagnostic(stage: stage, statusCode: response?.statusCode ?? status,
            host: url?.host, path: url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath },
            storedCookieScopes: cookies.map(scope), responseCookieScopes: responseCookies.map(scope),
            setCookieHeaderPresent: headers.keys.contains { $0.lowercased() == "set-cookie" },
            cookieAcceptPolicy: policy, storageAcceptPolicy: storagePolicy, httpShouldSetCookies: shouldSetCookies,
            redirectHost: redirectURL?.host,
            redirectPath: redirectURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath },
            scriptNavigationHost: scriptTarget?.host,
            scriptNavigationPath: scriptTarget.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath },
            containsScriptNavigation: navigation,
            bodyPreview: bodyPreview,
            cookieCount: cookies.count, studentInfoCookieCount: applicableCount))
    }

    private static func scriptNavigationTarget(body: Data?, relativeTo base: URL?) -> URL? {
        guard let body, body.count <= 12_000_000, let html = String(data: body, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #"location(?:\.href)?\s*=\s*["']([^"']+)["']|location\.replace\(\s*["']([^"']+)["']"#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)) else { return nil }
        let capture = match.range(at: 1).location == NSNotFound ? 2 : 1
        guard let range = Range(match.range(at: capture), in: html),
              let url = URL(string: String(html[range]), relativeTo: base)?.absoluteURL,
              url.scheme == "https", url.user == nil, url.password == nil,
              ["auth.wust.edu.cn", "bkjx.wust.edu.cn"].contains(url.host ?? ""),
              url.port == nil || url.port == 443 else { return nil }
        return url
    }

}
