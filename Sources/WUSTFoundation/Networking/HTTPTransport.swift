import Foundation

/// Stateless: sessions and their Cookie jars always belong to the caller/account.
/// No authentication recovery, business-code parsing, or implicit mutation replay.
struct HTTPTransport: Sendable {
    func send(_ request: URLRequest, using session: URLSession,
              replay: RequestReplayPolicy = .never,
              redirect: HTTPRedirectPolicy = .follow,
              maximumResponseBytes: Int? = nil) async throws -> HTTPResponse {
        var retried = false
        while true {
            try Task.checkCancellation()
            let result: (Data, URLResponse)
            do {
                if case .reject = redirect {
                    result = try await session.data(for: request, delegate: HTTPNoRedirectDelegate())
                } else {
                    result = try await session.data(for: request)
                }
            } catch let error as URLError where replay == .readOnly && !retried &&
                [URLError.timedOut, .networkConnectionLost].contains(error.code) {
                retried = true
                try await Task.sleep(nanoseconds: 150_000_000)
                continue
            }
            try Task.checkCancellation()
            guard let http = result.1 as? HTTPURLResponse, let url = http.url else {
                throw HTTPError.invalidResponse
            }
            if let limit = maximumResponseBytes, result.0.count > limit { throw HTTPError.responseTooLarge }
            guard let requestedURL = request.url else { throw HTTPError.invalidResponse }
            let response = HTTPResponse(data: result.0, http: http, url: url)
            try response.validateRedirect(redirect, requestedURL: requestedURL)
            return response
        }
    }
}

private final class HTTPNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
