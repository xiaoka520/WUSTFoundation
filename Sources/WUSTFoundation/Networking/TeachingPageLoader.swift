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
    /// every hop. Only recognized sign-in and gateway endpoints carry authentication meaning.
    func fetch(_ request: URLRequest, using session: URLSession) async throws -> Page {
        let response: HTTPResponse
        do {
            response = try await HTTPTransport().send(request, using: session, replay: .readOnly,
                                                      redirect: .sameResource,
                                                      maximumResponseBytes: 8 * 1024 * 1024)
        } catch HTTPError.unexpectedRedirect(let url) {
            if let url, let target = AuthServerNavigation.target(for: url) {
                if target.requiresUserVerification { throw AuthServerLoginError.gatewayVerificationRequired }
                if target.requiresLogin { throw Failure.authenticationRequired }
            }
            throw HTTPError.unexpectedRedirect(url)
        }
        guard let original = request.url else { throw WUSTOperation.teaching.issue(.missing, "requestURL") }
        if response.http.statusCode == 401 {
            throw Failure.authenticationRequired
        }
        try response.validate(redirect: .sameResource, requestedURL: original)
        let html = try response.businessHTMLText()
        if let target = AuthServerNavigation.teachingAuthenticationTarget(data: response.data, url: response.url) {
            if target.requiresUserVerification { throw AuthServerLoginError.gatewayVerificationRequired }
            throw Failure.authenticationRequired
        }
        return Page(html: html, url: response.url, response: response.http)
    }
}
