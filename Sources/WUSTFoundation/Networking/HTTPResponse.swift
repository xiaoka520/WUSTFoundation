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
            throw HTTPError.unexpectedRedirect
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

    /// True when a redirect from `from` to `to` may be followed under this policy. The same
    /// rule is applied to every hop in `HTTPTransport` and to the final response.
    static func validate(_ policy: HTTPRedirectPolicy, from source: URL, to target: URL) -> Bool {
        switch policy {
        case .follow, .reject: return true
        case .sameOrigin, .sameResource:
            guard target.scheme == source.scheme, target.host == source.host,
                  target.port == source.port else { return false }
            if case .sameResource = policy, target.path != source.path { return false }
            return true
        }
    }
}
