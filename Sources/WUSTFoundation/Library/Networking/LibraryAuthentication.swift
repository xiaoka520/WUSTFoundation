import Foundation

public enum LibraryAuthentication {
    public static let serviceURL = URL(string: "https://libsys.wust.edu.cn:443/meta-local/opac/cas/rosetta")!
    public static var loginURL: URL {
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: serviceURL.absoluteString)]
        return components.url!
    }

    static func establish(using session: URLSession) async throws {
        var request = URLRequest(url: loginURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 30
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request, delegate: LibrarySSORedirectDelegate())
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw LibraryError.invalidResponse }
        if url.host == "auth.wust.edu.cn", let html = String(data: data, encoding: .utf8), html.contains("应用未注册") {
            throw LibraryError.casServiceNotRegistered
        }
        if http.statusCode == 401 || (300..<400).contains(http.statusCode) ||
            ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host ?? "") {
            throw LibraryError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw LibraryError.unexpectedStatusCode(http.statusCode) }
        guard url.scheme == "https", url.host == "libsys.wust.edu.cn", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil else { throw LibraryError.unexpectedRedirect }
    }
}

final class LibrarySSORedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func permits(_ request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil,
              ["auth.wust.edu.cn", "libsys.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host ?? ""),
              request.httpMethod == "GET" || request.httpMethod == "HEAD",
              request.httpBody == nil, request.httpBodyStream == nil else { return false }
        return true
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(permits(request) ? request : nil)
    }
}
