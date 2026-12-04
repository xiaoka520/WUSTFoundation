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
        switch redirect {
        case .follow, .reject: break
        case .sameOrigin, .sameResource:
            guard url.scheme == requestedURL.scheme, url.host == requestedURL.host,
                  url.port == requestedURL.port else { throw HTTPError.unexpectedRedirect }
            if case .sameResource = redirect, url.path != requestedURL.path { throw HTTPError.unexpectedRedirect }
        }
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
}
