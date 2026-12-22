import Foundation

extension WUSTLoginClient {
    /// Restore only a snapshot belonging to this campus profile. Never initiate a login here.
    public static func restoreZhihuishuSession(_ snapshot: ZhihuishuSessionSnapshot,
                                               studentID: String) async throws -> ZhihuishuSchoolSession? {
        let candidate = try ZhihuishuSchoolSession(studentID: studentID)
        return try await candidate.restoreSession(snapshot) ? candidate : nil
    }

    /// A valid teaching session may still receive a CAS form for this particular service.
    /// Use an isolated school transport and keep all platform requests on the platform client.
    public func prepareZhihuishuSession(binding: AuthServerPasskeyBinding, applicationName: String,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> ZhihuishuSchoolSession {
        try requireIdleOperation()
        try AuthServerPasskeyService.validateBinding(binding)
        let generation = version
        let school = Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier)
        defer { school.invalidateAndCancel() }
        let client = try ZhihuishuSchoolSession(studentID: username)
        let identity = try PasskeyApplicationIdentity(applicationName: applicationName)
        try await client.signInThroughSchool(school) { url, html in
            try await AuthServerPasskeyService().makeSubmission(binding: binding, using: school,
                userAgent: identity.userAgent, html: html, loginURL: url, authenticate: authenticate)
        }
        try checkActive(generation)
        return client
    }

    /// Launch the school's 智慧树 application using an authenticated WUST session.
    /// Only the school CAS request uses the school cookie jar.
    public func prepareZhihuishuSession() async throws -> ZhihuishuSchoolSession {
        let client = try ZhihuishuSchoolSession(studentID: username)
        return try await withSchoolSession { school in
            try await client.signInThroughSchool(school)
            return client
        }
    }
}

enum ZhihuishuSchoolSSO {
    static let entry = URL(string: "https://zhsoc.zhihuishu.com/api/authorize?source=wust")!
    static let service = "https://zhsoc.zhihuishu.com/api/callback?source=wust&platformType=1"
    private static let invalid = ZhihuishuLoginError.invalidResponse
    private static let verification = ZhihuishuLoginError.additionalVerificationRequired

    typealias Submit = @Sendable (URL, String) async throws -> URLRequest

    static func exchange(studentID: String, school: URLSession, candidate: URLSession, submit: Submit? = nil) async throws -> String {
        let cas = try await redirect(entry, using: candidate)
        try validate(cas, host: "auth.wust.edu.cn", path: "/authserver/login")
        guard try value("service", in: cas) == service,
              URLComponents(url: cas, resolvingAgainstBaseURL: false)?.queryItems?.count == 1 else { throw invalid }

        let callback = try await redirect(cas, using: school, submit: submit)
        try validate(callback, host: "zhsoc.zhihuishu.com", path: "/api/callback")
        guard try value("source", in: callback) == "wust", try value("platformType", in: callback) == "1",
              try value("ticket", in: callback) != nil else { throw invalid }
        let oauth = try await redirect(callback, using: candidate)
        try validate(oauth, host: "user.zhihuishu.com", path: "/zhsuser/oauth/school/ssologin/callback")
        let transit = try await redirect(oauth, using: candidate)
        let key = try transitKey(transit)
        let profile: Profile = try await fetch("user/cache/" + key, using: candidate)
        try profile.check(studentID)
        let result: Credential = try await fetch("login/code/skipSet/" + key, post: true, using: candidate)
        guard result.status == 1, let password = result.rt?.pwd, !password.isEmpty else { throw verification }
        return password
    }

    private static func validate(_ url: URL, host: String, path: String) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == host, parts.percentEncodedPath == path,
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              parts.fragment == nil else { throw invalid }
    }

    private static func value(_ name: String, in url: URL) throws -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == name } ?? []
        guard items.count <= 1 else { throw invalid }
        guard let value = items.first?.value, !value.isEmpty else { return nil }
        return value
    }

    static func transitKey(_ url: URL) throws -> String {
        try validate(url, host: "login.zhihuishu.com", path: "/wxTransit/3")
        guard try value("isLock", in: url) != "1", let key = try value("cacheId", in: url),
              UUID(uuidString: key) != nil else { throw verification }
        return key
    }

    struct Profile: Decodable {
        struct User: Decodable {
            struct Certification: Decodable { let schoolId: Int; let code: String? }
            struct Binding: Decodable { let type: String? }
            let certifyList: [Certification]?
            let mobile: String?
            let openUserList: [Binding]?
        }
        let status: Int
        let rt: User?

        func check(_ studentID: String) throws {
            guard status == 200, let rt,
                  rt.mobile?.isEmpty == false || rt.openUserList?.contains(where: { $0.type == "WECHAT" }) == true,
                  rt.certifyList?.contains(where: { $0.schoolId == 843 && $0.code == studentID }) == true
            else { throw verification }
        }
    }

    private struct Credential: Decodable {
        struct Result: Decodable { let pwd: String? }
        let status: Int
        let rt: Result?
    }

    private static func redirect(_ url: URL, using session: URLSession, submit: Submit? = nil) async throws -> URL {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        AuthServerRequestHeaders.apply(to: &request, ajax: false)
        let (data, raw) = try await session.data(for: request, delegate: StopRedirect())
        guard let http = raw as? HTTPURLResponse, http.url == url else { throw invalid }
        if http.statusCode == 200 || http.statusCode == 401 {
            if url.host == "auth.wust.edu.cn" {
                try AuthServerNavigation.checkGateway(data: data, url: url)
                if http.statusCode == 401 { throw WUSTLoginClientError.notAuthenticated }
                switch try AuthServerNavigation.loginPage(in: data) {
                case .form:
                    guard let submit else { throw WUSTLoginClientError.notAuthenticated }
                    try Task.checkCancellation()
                    let form = try await submit(url, AuthServerLoginService.decodePage(data))
                    guard form.url == url, form.httpMethod == "POST" else { throw invalid }
                    try Task.checkCancellation()
                    let (_, result) = try await session.data(for: form, delegate: StopRedirect())
                    guard let response = result as? HTTPURLResponse, response.url == url,
                          [302, 303].contains(response.statusCode),
                          let location = response.value(forHTTPHeaderField: "Location"),
                          let callback = URL(string: location), callback.host == "zhsoc.zhihuishu.com"
                    else { throw verification }
                    return callback
                case .unregistered: throw ZhihuishuLoginError.schoolUnavailable
                case .unknown: throw invalid
                }
            }
            throw verification
        }
        guard [301, 302, 303, 307, 308].contains(http.statusCode) else {
            throw ZhihuishuLoginError.unexpectedStatusCode(http.statusCode)
        }
        guard let location = http.value(forHTTPHeaderField: "Location"),
              let next = URL(string: location, relativeTo: url)?.absoluteURL else { throw invalid }
        return next
    }

    private static func fetch<T: Decodable>(_ path: String, post: Bool = false, using session: URLSession) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://user.zhihuishu.com/zhsuser/" + path) else { throw invalid }
        var request = ZhihuishuSchoolSession.request(url)
        if post { request.httpMethod = "POST" }
        let (data, raw) = try await session.data(for: request, delegate: StopRedirect())
        guard let http = raw as? HTTPURLResponse, http.url == url, data.count < 1_000_000 else { throw invalid }
        guard http.statusCode == 200 else { throw ZhihuishuLoginError.unexpectedStatusCode(http.statusCode) }
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw invalid }
        return value
    }

    private final class StopRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
