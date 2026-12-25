import Foundation

extension WUSTLoginClient {
    /// Prepare a school service on the current authenticated transport before
    /// visiting its own login page. The caller must still verify the business read.
    /// No credentials are submitted and no ticket is exposed to the caller.
    public func prepareSchoolService(_ site: SchoolLoginDestination) async throws -> Bool {
        let generation = version
        try checkActive(generation)
        guard sessions.signInState != .signedOut, let userAgent = sessions.loginUserAgent,
              let request = SchoolServiceTicket.request(for: site, userAgent: userAgent) else { return false }
        let task: Task<Bool, Error>
        if let pending = sessions.serviceTickets[site] {
            task = pending
        } else {
            let session = sessions.session
            guard let url = request.url,
                  session.configuration.httpCookieStorage?.cookies(for: url)?.contains(where: {
                      $0.name == "CASTGC" && !$0.value.isEmpty
                  }) == true else { return false }
            task = Task {
                do {
                    let landed = try await SchoolServiceTicket.exchange(request, for: site, using: session)
                    try checkActive(generation)
                    if !landed { sessions.serviceTickets[site] = nil }
                    return landed
                } catch {
                    if version == generation { sessions.serviceTickets[site] = nil }
                    throw error
                }
            }
            sessions.serviceTickets[site] = task
        }
        let result = try await task.value
        try checkActive(generation)
        return result
    }
}

final class SchoolServiceTicket: NSObject, URLSessionTaskDelegate, Sendable {
    let service: URL
    init(service: URL) { self.service = service }

    static func request(for site: SchoolLoginDestination, userAgent: String) -> URLRequest? {
        switch site {
        case .secondClass, .campusShuttle, .library: break
        default: return nil
        }
        var parts = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        parts.queryItems = [URLQueryItem(name: "service", value: AuthServerNavigation.serviceIdentifier(for: site.serviceURL))]
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func exchange(_ request: URLRequest, for site: SchoolLoginDestination, using session: URLSession) async throws -> Bool {
        let service = site.serviceURL
        let (data, response) = try await AuthServerLoginService.load(request, using: session,
            delegate: SchoolServiceTicket(service: service))
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw AuthServerLoginError.invalidResponse }
        try AuthServerNavigation.checkGateway(data: data, url: url)
        if http.statusCode == 200, url.host == "auth.wust.edu.cn", url.path == "/authserver/login",
           case .form = try AuthServerNavigation.loginPage(in: data) { return false }
        guard AuthServerNavigation.reachedService(service, at: url) else {
            throw AuthServerLoginError.responseFailure(.unexpectedHost)
        }
        // The portal may redirect to an HTTP home page after setting its cookie.
        // Never follow that redirect. The HTTPS portal API checks the session.
        guard http.statusCode == 200 || (site == .campusShuttle && url.path == service.path && http.statusCode == 302)
        else { throw AuthServerLoginError.unexpectedStatusCode(http.statusCode) }
        return true
    }

    func permits(_ request: URLRequest, from origin: URL?) -> Bool {
        guard let url = request.url, request.httpMethod == "GET",
              request.httpBody == nil, request.httpBodyStream == nil,
              AuthServerNavigation.reachedService(service, at: url) else { return false }
        if origin?.host == "auth.wust.edu.cn" { return url.path == service.path }
        return origin?.host == service.host
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(permits(request, from: response.url) ? request : nil)
    }
}
