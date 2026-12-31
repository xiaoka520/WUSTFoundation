import Foundation

extension WUSTLoginClient {
    /// Prepare a school service on the current authenticated transport before
    /// visiting its own login page. The caller must still verify the business read.
    /// No credentials are submitted and no ticket is exposed to the caller.
    /// Pass refreshing only after the business session was rejected. Concurrent refreshes
    /// still share one exchange. A previously consumed ticket is never stored.
    public func prepareSchoolService(_ site: SchoolLoginDestination, refreshing: Bool = false) async throws -> Bool {
        do { return try await prepareSchoolServiceCore(site, refreshing: refreshing) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func prepareSchoolServiceCore(_ site: SchoolLoginDestination, refreshing: Bool = false) async throws -> Bool {
        let generation = version
        try checkActive(generation)
        guard site != .personalCenter, sessions.signInState != .signedOut,
              let userAgent = sessions.loginUserAgent,
              let request = SchoolServiceTicket.request(for: site, userAgent: userAgent) else { return false }
        let task: Task<Bool, Error>
        if let pending = sessions.serviceTickets[site] {
            task = pending
        } else {
            if !refreshing && sessions.preparedServices.contains(site) { return true }
            sessions.preparedServices.remove(site)
            let session = sessions.session
            guard let url = request.url,
                  session.configuration.httpCookieStorage?.cookies(for: url)?.contains(where: {
                      !$0.value.isEmpty && ($0.name == "CASTGC" || (refreshing && $0.name != "MULTIFACTOR_BROWSER_FINGERPRINT"))
                  }) == true else { return false }
            task = Task {
                defer { if version == generation { sessions.serviceTickets[site] = nil } }
                let landed = try await SchoolServiceTicket.exchange(request, for: site, using: session)
                try checkActive(generation)
                if landed { sessions.preparedServices.insert(site) }
                return landed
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
        guard site != .teaching else { return nil }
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
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw WUSTOperation.login.issue(.unexpectedContent, "http") }
        if http.statusCode == 200 { try ParsingDiagnostics.inspectPage(data) }
        try AuthServerNavigation.checkGateway(data: data, url: url)
        // Only a form on the original CAS request is a negative result. A protected
        // site's 401, gateway or redirect elsewhere says nothing about CAS validity.
        if url == request.url {
            guard http.statusCode == 200 else { throw AuthServerLoginError.unexpectedStatusCode(http.statusCode) }
            guard case .form = try AuthServerNavigation.loginPage(in: data) else {
                throw WUSTOperation.login.issue(.unexpectedContent, "loginPage")
            }
            return false
        }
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
              let origin, origin.scheme == "https", (origin.port ?? 443) == 443,
              origin.user == nil, origin.password == nil else { return false }
        if origin.host == "auth.wust.edu.cn" {
            return origin.path == "/authserver/login" && AuthServerNavigation.reachedService(service, at: url)
                && url.path == service.path
        }
        if service == ChaoxingInbox.entry {
            return ChaoxingInbox.hosts.contains(origin.host ?? "") && ChaoxingInbox.permitsRedirect(to: url)
        }
        return origin.host == service.host && AuthServerNavigation.reachedService(service, at: url)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let next = NoticeURL.secureCallbackRequest(request, from: response) ?? request
        completionHandler(permits(next, from: response.url) ? next : nil)
    }
}
