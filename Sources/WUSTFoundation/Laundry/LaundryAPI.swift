import Foundation
struct LaundryAPI: Sendable {
    enum Profile: Sendable {
        case iosApp
        case safari
        case showerH5
        case signedApp
    }
    private static let baseURL = URL(string: "https://\(DeviceHosts.laundryAPI)/")!
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    private let profile: Profile
    private let session: URLSession
    init(profile: Profile, session: URLSession? = nil) {
        self.profile = profile
        self.session = session ?? Self.defaultSession
    }
    func post<Payload: Decodable>(_ path: String, fields: [String: String]) async throws -> Payload? {
        let response: Response<Payload> = try await request(path, method: "POST", fields: fields)
        return response.data
    }
    struct Response<Payload> {
        let data: Payload?
        let observedAt: Date
        let serverDate: Date
        let containsData: Bool

        func requiredData(for operation: WUSTOperation) throws -> Payload {
            guard let data else {
                throw operation.issue(containsData ? .null : .missing, "data",
                                      actualField: containsData ? .null : .missing)
            }
            return data
        }
    }
    func request<Payload: Decodable>(
        _ path: String, method: String, fields: [String: String]
    ) async throws -> Response<Payload> {
        var form = URLComponents()
        form.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let body = form.percentEncodedQuery else { throw LaundryQueryError.responseFailure(.invalidRequest) }
        let encoded = body.replacingOccurrences(of: "+", with: "%2B")
        var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if method == "GET" { components.percentEncodedQuery = encoded }
        guard let url = components.url else { throw LaundryQueryError.responseFailure(.invalidRequest) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        switch profile {
        case .signedApp:
            let milliseconds = Int64(Date().timeIntervalSince1970 * 1_000)
            for (field, value) in LaundryAppSignature.headers(
                token: fields["token"] ?? "", path: components.percentEncodedPath,
                timestampMilliseconds: milliseconds
            ) {
                request.setValue(value, forHTTPHeaderField: field)
            }
        case .iosApp:
            request.setValue("ios_app", forHTTPHeaderField: "channel")
            request.setValue("1.28.2", forHTTPHeaderField: "Version")
            request.setValue(
                "QEUser/1.28.2 (com.\(DeviceHosts.laundryScheme).QEUser; build:2; iOS 16.5.0) Alamofire/5.6.4",
                forHTTPHeaderField: "User-Agent"
            )
        case .showerH5:
            request.setValue("https://\(DeviceHosts.laundryWeb)/", forHTTPHeaderField: "Referer")
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 AlipayClient/10.5.28 Language/zh-Hans Nebula/1.8.2301200 Ariver/8.8.20.2.2303 NeBulaPipPlugin/0.0.1",
                forHTTPHeaderField: "User-Agent"
            )
        case .safari:
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Safari/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
        }
        if method != "GET" { request.httpBody = Data(encoded.utf8) }
        let (data, response) = try await HTTPTransport().bounded(request, limit: 8_000_000, using: session, delegate: RejectLaundryRedirects())
        let observedAt = Date()
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw LaundryQueryError.responseFailure(.nonHTTPResponse) }
        guard http.url == url else { throw LaundryQueryError.responseFailure(.unexpectedRedirect) }
        guard http.statusCode == 200 else { throw LaundryQueryError.unexpectedStatusCode(http.statusCode) }
        // Preserve the decoding category and coding path until the public operation boundary.
        try ParsingDiagnostics.validate(data, expecting: .json)
        let envelope = try JSONDecoder().decode(Envelope<Payload>.self, from: data)
        guard envelope.code == 0 else { throw LaundryQueryError.rejected(envelope.code) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        let serverDate = http.value(forHTTPHeaderField: "Date").flatMap(formatter.date(from:)) ?? observedAt
        return Response(data: envelope.data, observedAt: observedAt, serverDate: serverDate, containsData: envelope.containsData)
    }
    private struct Envelope<Payload: Decodable>: Decodable {
        let code: Int
        let containsData: Bool
        let data: Payload?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            code = try container.laundryInteger(forKey: .code)
            containsData = container.contains(.data)
            data = code == 0 ? try container.decodeIfPresent(Payload.self, forKey: .data) : nil
        }
        private enum CodingKeys: String, CodingKey { case code, data }
    }
}
private final class RejectLaundryRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
