import Foundation
extension WUSTLoginClient {
    /// 使用已保存的会话和当前学号恢复智慧树登录。
    public static func restoreZhihuishuSession(_ snapshot: ZhihuishuSessionSnapshot,
                                               studentID: String) async throws -> ZhihuishuSchoolSession? {
        do { return try await restoreZhihuishuSessionCore(snapshot, studentID: studentID) }
        catch { throw WUSTOperation.zhihuishuLogin.outward(error) }
    }

    static func restoreZhihuishuSessionCore(_ snapshot: ZhihuishuSessionSnapshot,
                                               studentID: String) async throws -> ZhihuishuSchoolSession? {
        let candidate = try ZhihuishuSchoolSession(studentID: studentID)
        return try await candidate.restoreSession(snapshot) ? candidate : nil
    }
    /// 使用校园身份建立智慧树会话，后续查询应复用该会话。
    public func prepareZhihuishuSession(binding: AuthServerPasskeyBinding, applicationName: String,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> ZhihuishuSchoolSession {
        do { return try await prepareZhihuishuSessionCore(binding: binding, applicationName: applicationName, authenticate: authenticate) }
        catch { throw WUSTOperation.zhihuishuLogin.outward(error) }
    }

    func prepareZhihuishuSessionCore(binding: AuthServerPasskeyBinding, applicationName: String,
        authenticate: @escaping @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion
    ) async throws -> ZhihuishuSchoolSession {
        if sessions.signInState == .signedOut {
            _ = try await loginWithPasskey(binding: binding, applicationName: applicationName, authenticate: authenticate)
        }
        return try await prepareZhihuishuSession()
    }
    /// 使用校园身份建立智慧树会话，后续查询应复用该会话。
    public func prepareZhihuishuSession() async throws -> ZhihuishuSchoolSession {
        do { return try await prepareZhihuishuSessionCore() }
        catch { throw WUSTOperation.zhihuishuLogin.outward(error) }
    }

    func prepareZhihuishuSessionCore() async throws -> ZhihuishuSchoolSession {
        let client = try ZhihuishuSchoolSession(studentID: username)
        let agent = sessions.loginUserAgent
        return try await withSchoolSessionCore { school in
            try await client.signInThroughSchool(school, loginUserAgent: agent)
            return client
        }
    }
}
enum ZhihuishuSchoolSSO {
    static let entry = URL(string: "https://zhsoc.zhihuishu.com/api/authorize?source=wust")!
    static let service = "https://zhsoc.zhihuishu.com/api/callback?source=wust&platformType=1"
    private static let verification = ZhihuishuLoginError.additionalVerificationRequired
    static func exchange(studentID: String, school: URLSession, candidate: URLSession, loginUserAgent: String? = nil) async throws -> String {
        let cas = try await redirect(entry, using: candidate)
        try validate(cas, host: "auth.wust.edu.cn", path: "/authserver/login")
        guard try value("service", in: cas) == service,
              URLComponents(url: cas, resolvingAgainstBaseURL: false)?.queryItems?.count == 1 else { throw WUSTOperation.zhihuishuLogin.issue(.redirect, "casURL") }
        let callback = try await redirect(cas, using: school, loginUserAgent: loginUserAgent)
        try validate(callback, host: "zhsoc.zhihuishu.com", path: "/api/callback")
        guard try value("source", in: callback) == "wust", try value("platformType", in: callback) == "1",
              try value("ticket", in: callback) != nil else { throw WUSTOperation.zhihuishuLogin.issue(.redirect, "callback") }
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
              parts.fragment == nil else { throw WUSTOperation.zhihuishuLogin.issue(.redirect, "origin") }
    }
    private static func value(_ name: String, in url: URL) throws -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == name } ?? []
        guard items.count <= 1 else { throw WUSTOperation.zhihuishuLogin.issue(.inconsistent, "query") }
        guard let value = items.first?.value, !value.isEmpty else { return nil }
        return value
    }
    static func transitKey(_ url: URL) throws -> String {
        try validate(url, host: "login.zhihuishu.com", path: "/wxTransit/3")
        guard try value("isLock", in: url) != "1" else { throw verification }
        guard let key = try value("cacheId", in: url) else {
            throw WUSTOperation.zhihuishuLogin.issue(.missing, "cacheId")
        }
        guard UUID(uuidString: key) != nil else {
            throw WUSTOperation.zhihuishuLogin.issue(.format, "cacheId")
        }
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
    private static func redirect(_ url: URL, using session: URLSession, loginUserAgent: String? = nil) async throws -> URL {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        AuthServerRequestHeaders.apply(to: &request, ajax: false)
        if let loginUserAgent { request.setValue(loginUserAgent, forHTTPHeaderField: "User-Agent") }
        let (data, raw) = try await HTTPTransport().bounded(request, limit: 1_000_000, using: session, delegate: StopRedirect())
        guard let http = raw as? HTTPURLResponse, http.url == url else { throw WUSTOperation.zhihuishuLogin.issue(.redirect, "responseURL") }
        if http.statusCode == 200 { try ParsingDiagnostics.inspectPage(data) }
        if http.statusCode == 200 || http.statusCode == 401 {
            if url.host == "auth.wust.edu.cn" {
                try AuthServerNavigation.checkGateway(data: data, url: url)
                if http.statusCode == 401 { throw WUSTLoginClientError.notAuthenticated }
                switch try AuthServerNavigation.loginPage(in: data) {
                case .form: throw WUSTLoginClientError.notAuthenticated
                case .unregistered: throw ZhihuishuLoginError.schoolUnavailable
                case .unknown: throw WUSTOperation.zhihuishuLogin.issue(.unexpectedContent, "loginPage")
                }
            }
            throw verification
        }
        guard [301, 302, 303, 307, 308].contains(http.statusCode) else {
            throw ZhihuishuLoginError.unexpectedStatusCode(http.statusCode)
        }
        guard let location = http.value(forHTTPHeaderField: "Location"),
              let next = URL(string: location, relativeTo: url)?.absoluteURL else { throw WUSTOperation.zhihuishuLogin.issue(.redirect, "location") }
        return next
    }
    private static func fetch<T: Decodable>(_ path: String, post: Bool = false, using session: URLSession) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://user.zhihuishu.com/zhsuser/" + path) else { throw WUSTOperation.zhihuishuLogin.issue(.format, "requestURL") }
        var request = ZhihuishuSchoolSession.request(url)
        if post { request.httpMethod = "POST" }
        let (data, raw) = try await HTTPTransport().bounded(request, limit: 1_000_000, using: session, delegate: StopRedirect())
        guard let http = raw as? HTTPURLResponse, http.url == url, data.count < 1_000_000 else { throw WUSTOperation.zhihuishuLogin.issue(.redirect, "responseURL") }
        guard http.statusCode == 200 else { throw ZhihuishuLoginError.unexpectedStatusCode(http.statusCode) }
        return try WUSTOperation.zhihuishuLogin.decode(T.self, from: data)
    }
    private final class StopRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
