import Foundation

/// Shared teaching HTML rules; domain adapters preserve their public error types.
struct TeachingPageLoader: Sendable {
    enum Failure: Error { case authenticationRequired }

    struct Page {
        let html: String
        let url: URL
        let response: HTTPURLResponse
    }

    /// Fetches a `bkjx.wust.edu.cn` page. The same-resource redirect policy is enforced on
    /// every hop, so a redirect to another host (the auth server, a gateway) is never followed
    /// with the caller's cookies. Such a redirect is an expired session, not a parse failure.
    func fetch(_ request: URLRequest, using session: URLSession) async throws -> Page {
        let response: HTTPResponse
        do {
            response = try await HTTPTransport().send(request, using: session, replay: .readOnly,
                                                      redirect: .sameResource,
                                                      maximumResponseBytes: 8 * 1024 * 1024)
        } catch HTTPError.unexpectedRedirect {
            throw Failure.authenticationRequired
        }
        guard let original = request.url else { throw HTTPError.invalidResponse }
        if response.http.statusCode == 401 ||
            ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(response.url.host ?? "") {
            throw Failure.authenticationRequired
        }
        try response.validate(redirect: .sameResource, requestedURL: original)
        if AuthServerNavigation.redirectsToAuthentication(data: response.data, url: response.url) {
            throw Failure.authenticationRequired
        }
        let html = try response.text(encoding: SiteConfiguration.teaching.textEncoding)
        return Page(html: html, url: response.url, response: response.http)
    }
}
