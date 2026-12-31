import Foundation

struct HTTPResponse {
    let data: Data
    let http: HTTPURLResponse
    let url: URL

    func validate(statuses: Range<Int> = 200..<201, redirect: HTTPRedirectPolicy = .follow,
                  requestedURL: URL) throws {
        guard statuses.contains(http.statusCode) else { throw HTTPError.unacceptableStatus(http.statusCode) }
        try validateRedirect(redirect, requestedURL: requestedURL)
    }

    func validateRedirect(_ redirect: HTTPRedirectPolicy, requestedURL: URL) throws {
        guard HTTPRedirectPolicy.validate(redirect, from: requestedURL, to: url) else {
            throw HTTPError.unexpectedRedirect(url)
        }
    }

    static let legacyChinese = String.Encoding(rawValue:
        CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    /// A service landing on another authentication page must not silently renew the
    /// user's account. Only a confirmed sign-in form qualifies for session recovery.
    func landedOnSchoolLogin() throws -> Bool {
        guard ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host?.lowercased() ?? "") else { return false }
        guard let target = AuthServerNavigation.target(for: url) else { throw WUSTFailureReason.redirect }
        if target.requiresUserVerification { throw WUSTFailureReason.gateway }
        guard http.statusCode == 200 else { throw WUSTFailureReason.http(http.statusCode) }
        try ParsingDiagnostics.inspectPage(data)
        guard target.requiresLogin else { throw WUSTFailureReason.redirect }
        guard case .form = try AuthServerNavigation.loginPage(in: data) else { throw WUSTFailureReason.unexpectedContent }
        return true
    }

    /// Validate business HTML without interpreting arbitrary password fields as CAS expiry.
    func businessHTMLText() throws -> String {
        let text = try htmlText()
        switch ParsingDiagnostics.shape(data) {
        case .blank: throw WUSTFailureReason.empty
        case .json: throw WUSTFailureReason.unexpectedContent
        case .html: try ParsingDiagnostics.checkPage(text, rejectLogin: true)
        case .other: break // Some endpoints return a text fragment rather than a document.
        }
        return text
    }

    /// 部分校园页面声明旧编码却实际使用 UTF-8。仅对明确声明的中文编码回退。
    func htmlText() throws -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        guard ["gbk", "gb2312", "gb18030"].contains(http.textEncodingName?.lowercased() ?? "") else {
            throw HTTPError.invalidEncoding
        }
        return try text(encoding: Self.legacyChinese)
    }

    func text(encoding: String.Encoding = .utf8) throws -> String {
        guard let text = String(data: data, encoding: encoding) else { throw HTTPError.invalidEncoding }
        return text
    }
}

enum HTTPRedirectPolicy: Sendable {
    /// Use the supplied session's normal redirect behavior.
    case follow
    /// Stop before the next request; services interpret the original 3xx response.
    case reject
    /// Follow, then validate the final origin/resource. Not a credential-forwarding policy.
    case sameOrigin
    case sameResource

    /// Validates a followed hop or the final response URL. The delegate handles `.reject`.
    static func validate(_ policy: HTTPRedirectPolicy, from source: URL, to target: URL) -> Bool {
        switch policy {
        case .follow, .reject: return true
        case .sameOrigin, .sameResource:
            guard target.scheme == source.scheme, target.host == source.host,
                  target.port == source.port, target.user == nil, target.password == nil else { return false }
            if case .sameResource = policy, target.path != source.path { return false }
            return true
        }
    }
}
