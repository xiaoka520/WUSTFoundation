import Foundation

/// 通过校园单点登录为图书馆建立会话。
public enum LibraryAuthentication {
    /// 认证票据对应的目标服务地址。
    public static let serviceURL = URL(string: "https://libsys.wust.edu.cn:443/meta-local/opac/cas/rosetta")!
    /// 当前服务的登录入口。
    public static var loginURL: URL {
        var components = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        components.queryItems = [URLQueryItem(name: "service", value: serviceURL.absoluteString)]
        return components.url!
    }

    static func establish(using session: URLSession) async throws {
        var request = URLRequest(url: loginURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 30
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session, delegate: LibrarySSORedirectDelegate())
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw WUSTOperation.libraryPage.issue(.unexpectedContent, "http") }
        try validateLanding(url: url, status: http.statusCode, data: data)
    }

    static func validateLanding(url: URL, status: Int, data: Data) throws {
        guard url.scheme == "https", (url.port ?? 443) == 443, url.user == nil, url.password == nil,
              let host = url.host, ["auth.wust.edu.cn", "libsys.wust.edu.cn", "atrust.wust.edu.cn"].contains(host),
              !(300..<400).contains(status) else { throw LibraryError.unexpectedRedirect }
        guard status == 200 else { throw LibraryError.ssoFailed(.httpStatus(status)) }
        if AuthServerNavigation.target(for: url)?.requiresGatewayVerification == true ||
            AuthServerNavigation.targets(in: data, relativeTo: url).contains(where: \.requiresGatewayVerification) {
            throw LibraryError.ssoFailed(.gatewayVerification)
        }
        if host == "libsys.wust.edu.cn" { return }
        guard host == "auth.wust.edu.cn" else { throw LibraryError.ssoFailed(.unrecognizedPage) }
        if AuthServerReAuthService.isView(url) { throw LibraryError.ssoFailed(.secondaryVerification) }
        switch try AuthServerNavigation.loginPage(in: data) {
        case .form: throw LibraryError.ssoFailed(.loginForm)
        case .unregistered: throw LibraryError.casServiceNotRegistered
        case .unknown: throw LibraryError.ssoFailed(.unrecognizedPage)
        }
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
