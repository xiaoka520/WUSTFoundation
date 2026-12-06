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
            let gate = HTTPRedirectGate(policy: redirect)
            do {
                // A size limit is enforced while the body streams in, so an oversized or
                // lying server is cut off instead of buffered whole and rejected afterwards.
                if let limit = maximumResponseBytes {
                    result = try await bounded(request, limit: limit, gate: gate, using: session)
                } else {
                    result = try await session.data(for: request, delegate: gate)
                }
                try gate.checkRefused()
            } catch let error as URLError where replay == .readOnly && !retried &&
                [URLError.timedOut, .networkConnectionLost].contains(error.code) {
                retried = true
                try await Task.sleep(nanoseconds: 150_000_000)
                continue
            }
            try Task.checkCancellation()
            guard let http = result.1 as? HTTPURLResponse else { throw HTTPError.invalidResponse }
            if let limit = maximumResponseBytes, result.0.count > limit { throw HTTPError.responseTooLarge }
            guard let url = http.url, let requestedURL = request.url else { throw HTTPError.invalidResponse }
            let response = HTTPResponse(data: result.0, http: http, url: url)
            try response.validateRedirect(redirect, requestedURL: requestedURL)
            return response
        }
    }

    /// `URLSession.bytes(for:)` exposes the body incrementally. `expectedContentLength` can be
    /// absent or wrong, so the running total is what actually enforces the limit. Leaving the
    /// loop cancels the underlying task through the async sequence's cancellation.
    private func bounded(_ request: URLRequest, limit: Int, gate: HTTPRedirectGate,
                         using session: URLSession) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: gate)
        try gate.checkRefused()
        if response.expectedContentLength > Int64(limit) { throw HTTPError.responseTooLarge }
        var data = Data()
        data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), Int64(limit))))
        for try await byte in bytes {
            guard data.count < limit else { throw HTTPError.responseTooLarge }
            data.append(byte)
        }
        return (data, response)
    }
}

/// Enforces the stricter redirect policies on every hop, before the next request is sent.
/// `.follow` and `.reject` keep URLSession's default behaviour.
private final class HTTPRedirectGate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: HTTPRedirectPolicy
    private let refused = HTTPFlag()

    init(policy: HTTPRedirectPolicy) { self.policy = policy }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let from = task.currentRequest?.url ?? response.url, let to = request.url,
              HTTPRedirectPolicy.validate(policy, from: from, to: to) else {
            refused.set()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    /// A refused hop ends the task with a transport-level cancellation; report the real cause.
    func checkRefused() throws {
        guard !refused.isSet else { throw HTTPError.unexpectedRedirect }
    }
}

private final class HTTPFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
