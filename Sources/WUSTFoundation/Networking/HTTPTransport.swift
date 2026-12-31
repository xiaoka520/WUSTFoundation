import Foundation

/// Stateless: sessions and their Cookie jars always belong to the caller/account.
/// No authentication recovery, business-code parsing, or implicit mutation replay.
struct HTTPTransport: Sendable {
    /// Shared ceiling for ordinary HTML and JSON pages. Downloads use their own limits.
    static let pageLimit = 8 * 1024 * 1024

    func send(_ request: URLRequest, using session: URLSession,
              replay: RequestReplayPolicy = .never,
              redirect: HTTPRedirectPolicy = .follow,
              maximumResponseBytes: Int? = nil) async throws -> HTTPResponse {
        var retried = false
        while true {
            try Task.checkCancellation()
            let result: (Data, URLResponse)
            let started = ParsingDiagnostics.trace == nil ? 0 : DispatchTime.now().uptimeNanoseconds
            let gate = HTTPRedirectGate(policy: redirect)
            do {
                // A size limit is enforced while the body streams in, so an oversized or
                // lying server is cut off instead of buffered whole and rejected afterwards.
                if let limit = maximumResponseBytes {
                    result = try await bounded(request, limit: limit, using: session, delegate: gate, retries: retried ? 1 : 0) { _ in
                        try gate.checkRefused()
                    }
                } else {
                    result = try await session.data(for: request, delegate: gate)
                    ParsingDiagnostics.trace?.report(start: started, status: (result.1 as? HTTPURLResponse)?.statusCode,
                        actual: ParsingDiagnostics.shape(result.0), mime: result.1.mimeType, retries: retried ? 1 : 0)
                }
                try gate.checkRefused()
            } catch let error as URLError where replay == .readOnly && !retried && request.httpBodyStream == nil &&
                [URLError.timedOut, .networkConnectionLost].contains(error.code) {
                if let trace = ParsingDiagnostics.trace {
                    trace.report(start: started, failure: trace.map(error), retries: 1)
                }
                retried = true
                try await Task.sleep(nanoseconds: 150_000_000)
                continue
            }
            try Task.checkCancellation()
            guard let http = result.1 as? HTTPURLResponse else { throw WUSTOperation.transport.issue(.unexpectedContent, "http") }
            if let limit = maximumResponseBytes, result.0.count > limit { throw HTTPError.responseTooLarge }
            guard let url = http.url, let requestedURL = request.url else { throw WUSTOperation.transport.issue(.missing, "responseURL") }
            let response = HTTPResponse(data: result.0, http: http, url: url)
            try response.validateRedirect(redirect, requestedURL: requestedURL)
            if !retried, request.httpBodyStream == nil, let delay = replay.retryDelay(for: http) {
                retried = true
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            return response
        }
    }

    /// `URLSession.bytes(for:)` exposes the body incrementally. `expectedContentLength` can be
    /// absent or wrong, so enforce the limit as bytes arrive as well.
    func bounded(_ request: URLRequest, limit: Int, using session: URLSession, delegate: URLSessionTaskDelegate? = nil,
                 retries: Int = 0, validateResponse: (URLResponse) throws -> Void = { _ in }) async throws -> (Data, URLResponse) {
        let start = DispatchTime.now().uptimeNanoseconds
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        // Cancel the live task on every early exit, including a rejected redirect.
        defer { bytes.task.cancel() }
        try Task.checkCancellation()
        do { try validateResponse(response) }
        catch {
            ParsingDiagnostics.trace?.report(start: start, status: (response as? HTTPURLResponse)?.statusCode,
                                             mime: response.mimeType, retries: retries)
            throw error
        }
        if response.expectedContentLength > Int64(limit) { throw HTTPError.responseTooLarge }
        var data = Data()
        data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), Int64(limit))))
        for try await byte in bytes {
            if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard data.count < limit else { throw HTTPError.responseTooLarge }
            data.append(byte)
        }
        if let trace = ParsingDiagnostics.trace,
           trace.operation.service != .campusCard, trace.operation.service != .authentication ||
            trace.operation == .registerPasskey || trace.operation == .recoverPassword {
            trace.report(start: start, status: (response as? HTTPURLResponse)?.statusCode,
                         actual: ParsingDiagnostics.shape(data), mime: response.mimeType, retries: retries)
        }
        return (data, response)
    }
}

/// Decides whether to follow each redirect before the next request is sent.
final class HTTPRedirectGate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: HTTPRedirectPolicy
    private enum Refusal {
        case none, target(URL?)
    }
    private let lock = NSLock()
    private var refusal = Refusal.none
    private var redirects = 0

    // Count hops rather than comparing URLs. CAS may revisit a URL after setting a cookie.
    func acceptHop() -> Bool {
        lock.withLock {
            redirects += 1
            if redirects <= 12 { return true }
            refusal = .target(nil)
            return false
        }
    }

    init(policy: HTTPRedirectPolicy) { self.policy = policy }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        if case .reject = policy {
            completionHandler(nil)
            return
        }
        guard acceptHop(), let from = response.url ?? task.currentRequest?.url, let to = request.url,
              HTTPRedirectPolicy.validate(policy, from: from, to: to) else {
            lock.withLock { refusal = .target(request.url) }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func checkRefused() throws {
        if case .target(let url) = lock.withLock({ refusal }) {
            throw HTTPError.unexpectedRedirect(url)
        }
    }
}
