import Foundation

/// Shared teaching HTML rules; domain adapters preserve their public error types.
struct TeachingPageLoader: Sendable {
    enum Failure: Error { case authenticationRequired }

    func fetch(_ request: URLRequest, using session: URLSession) async throws -> (html: String, url: URL) {
        let response = try await HTTPTransport().send(request, using: session, replay: .readOnly,
                                                      maximumResponseBytes: 8 * 1024 * 1024)
        guard let original = request.url else { throw HTTPError.invalidResponse }
        if response.http.statusCode == 401 ||
            ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(response.url.host ?? "") {
            throw Failure.authenticationRequired
        }
        try response.validate(redirect: .sameResource, requestedURL: original)
        if AuthServerNavigation.redirectsToAuthentication(data: response.data, url: response.url) {
            throw Failure.authenticationRequired
        }
        return (try response.text(encoding: SiteConfiguration.teaching.textEncoding), response.url)
    }
}
