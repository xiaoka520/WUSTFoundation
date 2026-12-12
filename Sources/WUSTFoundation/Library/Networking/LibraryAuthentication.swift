import Foundation
import SwiftSoup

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
        guard data.count <= 12_000_000, let html = String(data: data, encoding: .utf8),
              let page = try? SwiftSoup.parse(html) else { throw LibraryError.ssoFailed(.unrecognizedPage) }
        if try AuthServerPasswordResponse.credentialError(in: page) == .accountFrozen {
            throw AuthServerCredentialError.accountFrozen
        }
        if try page.text().contains("应用未注册") || page.title().contains("应用未注册") {
            throw LibraryError.casServiceNotRegistered
        }
        if try !page.select("form#pwdFromId, form#phoneFromId, form#loginFromId, form#qrLoginForm").isEmpty() {
            throw LibraryError.ssoFailed(.loginForm)
        }
        throw LibraryError.ssoFailed(.unrecognizedPage)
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
