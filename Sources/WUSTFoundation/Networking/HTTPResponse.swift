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

    /// 部分校园页面声明旧编码却实际使用 UTF-8。仅对明确声明的中文编码回退。
    func htmlText() throws -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        guard ["gbk", "gb2312", "gb18030"].contains(http.textEncodingName?.lowercased() ?? "") else {
            throw HTTPError.invalidEncoding
        }
        let raw = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return try text(encoding: String.Encoding(rawValue: raw))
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
