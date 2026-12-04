import Foundation

/// Request policy only. Never stores cookies, credentials, or authentication state.
struct SiteConfiguration: Sendable {
    var headers: [String: String] = [:]
    var cachePolicy: URLRequest.CachePolicy = .reloadIgnoringLocalCacheData
    var timeout: TimeInterval = 60
    var usesSessionCookies = true
    var textEncoding: String.Encoding = .utf8

    static let teaching = SiteConfiguration()

    func request(url: URL, method: String = "GET", cookie: String? = nil,
                 referer: URL? = nil) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = usesSessionCookies
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let referer { request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer") }
        return request
    }
}
