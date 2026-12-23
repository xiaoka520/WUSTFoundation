import Foundation

enum NoticeURL {
    static let campusCallback = URL(string: "https://www.wust.edu.cn/system/resource/code/auth/caslogin.jsp")!

    // The server validates the service identifier literally. This string is
    // only a CAS parameter, never a transport URL.
    static let campusServiceID = "http://www.wust.edu.cn/system/resource/code/auth/caslogin.jsp"

    // The site can return an absolute HTTP Location after accepting a CAS ticket.
    // Only upgrade its own GET callback. Never transmit a session over HTTP.
    static func secureCallbackRequest(_ request: URLRequest, from response: HTTPURLResponse) -> URLRequest? {
        guard let from = response.url, from.scheme == "https", (from.port ?? 443) == 443,
              (from.host == campusCallback.host && from.path == campusCallback.path) ||
              (from.host == "auth.wust.edu.cn" && from.path == "/authserver/login"),
              from.user == nil, from.password == nil, [301, 302, 303].contains(response.statusCode),
              request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              let url = request.url, url.scheme == "http", (url.port ?? 80) == 80,
              url.host == campusCallback.host, url.user == nil, url.password == nil,
              var target = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = target.percentEncodedPath
        let prefix = campusCallback.path + ";jsessionid="
        guard path == campusCallback.path || (path.hasPrefix(prefix) &&
            String(path.dropFirst(prefix.count)).range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil) else { return nil }
        target.percentEncodedPath = campusCallback.path
        target.scheme = "https"
        target.port = nil
        guard let upgraded = target.url else { return nil }
        var result = request
        result.url = upgraded
        return result
    }

    static func resolve(_ value: String, relativeTo base: URL) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func isUniversityURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              url.port == nil || url.port == 80 || url.port == 443 else { return false }
        return host == "wust.edu.cn" || host.hasSuffix(".wust.edu.cn")
    }

    static func isList(_ url: URL, source: NoticeSource) -> Bool {
        guard isUniversityURL(url), url.host?.lowercased() == source.listURL.host,
              url.query == nil else { return false }
        let path = source.listURL.path
        if url.path == path { return true }
        let prefix = String(path.dropLast(4)) + "/"
        guard url.path.hasPrefix(prefix) else { return false }
        return String(url.path.dropFirst(prefix.count)).range(of: #"\A[0-9]+\.htm\z"#, options: .regularExpression) != nil
    }

    static func isArticle(_ url: URL) -> Bool {
        if url.path.range(of: #"/info/[0-9]+/[0-9]+\.htm\z"#, options: .regularExpression) != nil { return true }
        guard url.path.hasSuffix("/info.jsp"),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return items.contains { $0.name == "urltype" && $0.value == "news.NewsContentUrl" }
    }
}
