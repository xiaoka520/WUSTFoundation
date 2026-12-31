import Foundation
public enum PTAError: LocalizedError, Sendable {
    case invalidAccount, loginRequired, loginRejected, captchaRequired, mfaRequired, requestFailed
    public var errorDescription: String? {
        switch self {
        case .invalidAccount: "请输入 PTA 邮箱或手机号和密码。"
        case .loginRequired: "请重新登录 PTA。"
        case .loginRejected: "PTA 未接受登录，请检查账号或使用官方登录。"
        case .captchaRequired: "PTA 要求人机验证。"
        case .mfaRequired: "PTA 要求多因素身份验证。"
        case .requestFailed: "PTA 请求失败。"
        }
    }
}
public struct PTASessionSnapshot: Codable, Sendable {
    public let account: String?
    fileprivate let cookies: [Cookie]
    fileprivate struct Cookie: Codable, Sendable {
        let domain, name, value, path: String
        let expires: Date?
        init?(_ cookie: HTTPCookie) {
            guard Self.domains.contains(cookie.domain) else { return nil }
            domain = cookie.domain
            name = cookie.name
            value = cookie.value
            path = cookie.path
            expires = cookie.expiresDate
        }
        static let domains = ["pintia.cn", ".pintia.cn", "passport.pintia.cn", ".passport.pintia.cn"]
        var restored: HTTPCookie? {
            guard Self.domains.contains(domain), expires.map({ $0 > Date() }) ?? true else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .domain: domain, .name: name, .value: value, .path: path, .secure: "TRUE"
            ]
            if let expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }
    }
}
private final class PTARedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
public final class PTAClient: Sendable {
    static let school = "武汉科技大学"
    private let session: URLSession
    public let account: String?
    init(account: String?, cookies: [HTTPCookie] = []) {
        self.account = account
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        for cookie in cookies {
            if let scoped = PTASessionSnapshot.Cookie(cookie)?.restored {
                config.httpCookieStorage?.setCookie(scoped)
            }
        }
        session = URLSession(configuration: config, delegate: PTARedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public func sessionSnapshot() -> PTASessionSnapshot {
        let cookies = session.configuration.httpCookieStorage?.cookies ?? []
        return PTASessionSnapshot(account: account, cookies: cookies.compactMap(PTASessionSnapshot.Cookie.init))
    }
    public static func restoreSession(_ snapshot: PTASessionSnapshot) async throws -> PTAClient? {
        do { return try await restoreSessionCore(snapshot) }
        catch { throw WUSTOperation.ptaLogin.outward(error) }
    }

    static func restoreSessionCore(_ snapshot: PTASessionSnapshot) async throws -> PTAClient? {
        let cookies = snapshot.cookies.compactMap(\.restored)
        guard !cookies.isEmpty else { return nil }
        let client = PTAClient(account: snapshot.account, cookies: cookies)
        do {
            try await client.validateSessionCore()
            return client
        } catch PTAError.loginRequired { return nil }
    }
    struct Login: Encodable {
        let email, phone: String?
        let password: String
        let rememberMe: Bool
        var ticket: String?
        var randStr: String?
        init(account: String, password: String, rememberMe: Bool) throws {
            guard !password.isEmpty else { throw PTAError.invalidAccount }
            self.password = password
            self.rememberMe = rememberMe
            if account.contains("@") {
                email = account
                phone = nil
            } else {
                let digits = account.hasPrefix("+86") ? String(account.dropFirst(3)) : account
                guard digits.utf8.count == 11, digits.utf8.allSatisfy({ (48...57).contains($0) })
                else { throw PTAError.invalidAccount }
                email = nil
                phone = "+86" + digits
            }
        }
    }
    public static func login(account: String, password: String, rememberMe: Bool = true,
                             automaticallyVerifyCaptcha: Bool = false) async throws -> PTAClient {
        do { return try await loginCore(account: account, password: password, rememberMe: rememberMe, automaticallyVerifyCaptcha: automaticallyVerifyCaptcha) }
        catch { throw WUSTOperation.ptaLogin.outward(error) }
    }

    static func loginCore(account: String, password: String, rememberMe: Bool = true,
                             automaticallyVerifyCaptcha: Bool = false) async throws -> PTAClient {
        struct Reply: Decodable { let requireMfa: Bool? }
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = try Login(account: account, password: password, rememberMe: rememberMe)
        let client = PTAClient(account: account)
        do { try await client.validateSessionCore() }
        catch PTAError.loginRequired {}
        try Task.checkCancellation()
        let loginURL = URL(string: "https://passport.pintia.cn/api/users/sessions")!
        let reply: Reply
        do { reply = try await client.request(loginURL, login: body) }
        catch PTAError.captchaRequired {
            guard automaticallyVerifyCaptcha else { throw PTAError.captchaRequired }
            #if os(macOS) || os(iOS)
            let result: PTACaptchaResult
            do { result = try await PTAAutomaticCaptcha().solve() }
            catch is CancellationError { throw CancellationError() }
            catch { throw PTAError.captchaRequired }
            body.ticket = result.ticket
            body.randStr = result.randStr
            try Task.checkCancellation()
            reply = try await client.request(loginURL, login: body)
            #else
            throw PTAError.captchaRequired
            #endif
        }
        guard reply.requireMfa != true else { throw PTAError.mfaRequired }
        try await client.validateSessionCore()
        return client
    }
    public func validateSession() async throws {
        do { return try await validateSessionCore() }
        catch { throw WUSTOperation.ptaLogin.outward(error) }
    }

    func validateSessionCore() async throws {
        struct Current: Decodable {
            struct User: Decodable { let id: String }
            let user: User?
            let emailLogin, phoneLogin: Bool?
        }
        let current: Current = try await request(URL(string: "https://passport.pintia.cn/api/u/current")!)
        if let user = current.user, !user.id.isEmpty { return }
        guard current.phoneLogin == false, current.emailLogin == false else { throw WUSTOperation.ptaLogin.issue(.inconsistent, "binding") }
        throw PTAError.loginRequired
    }
    public func fetchBoundStudents() async throws -> [PTAStudent] {
        do { return try await fetchBoundStudentsCore() }
        catch { throw WUSTOperation.ptaTasks.outward(error) }
    }

    func fetchBoundStudentsCore() async throws -> [PTAStudent] {
        struct Bindings: Decodable {
            struct Binding: Decodable {
                struct Organization: Decodable { let name: String? }
                let organization: Organization?
                let studentNumber, name: String?
            }
            let studentUsers: [Binding]
        }
        let data: Bindings = try await request(URL(string: "https://pintia.cn/api/student-users/bindings")!)
        return try data.studentUsers.compactMap {
            guard $0.organization?.name == Self.school else { return nil }
            guard let number = $0.studentNumber, let name = $0.name else { throw WUSTOperation.ptaLogin.issue(.missing, "studentNumber") }
            return PTAStudent(studentNumber: number, name: name)
        }
    }
    public func fetchCourseTasks(includeClosed: Bool = false) async throws -> [PTATask] {
        do { return try await fetchCourseTasksCore(includeClosed: includeClosed) }
        catch { throw WUSTOperation.ptaTasks.outward(error) }
    }

    func fetchCourseTasksCore(includeClosed: Bool = false) async throws -> [PTATask] {
        var page = 0
        var total: Int?
        var seen = Set<String>()
        var tasks = [PTATask]()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = ISO8601DateFormatter().string(from: calendar.startOfDay(for: Date()))
        let filter = includeClosed ? "{}" : "{\"endAtAfter\":\"\(today)\"}"
        repeat {
            try Task.checkCancellation()
            var url = URLComponents(string: "https://pintia.cn/api/problem-sets")!
            url.queryItems = [
                .init(name: "page", value: String(page)), .init(name: "limit", value: includeClosed ? "30" : "100"),
                .init(name: "order_by", value: "END_AT"), .init(name: "asc", value: "true"),
                .init(name: "filter", value: filter)
            ]
            let result: PTAPage = try await request(url.url!)
            guard total == nil || total == result.total,
                  result.problemSets.allSatisfy({ seen.insert($0.id).inserted }),
                  seen.count <= result.total, !result.problemSets.isEmpty || result.total == 0
            else { throw WUSTOperation.ptaTasks.issue(.inconsistent, "problemSets") }
            total = result.total
            tasks += try result.tasks()
            page += 1
        } while seen.count != total
        let now = Date()
        return tasks.filter { includeClosed || $0.status(at: now) != .closed }.sorted {
            if $0.deadline != $1.deadline { return ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
    private func request<T: Decodable>(_ url: URL, login: Login? = nil) async throws -> T {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://pintia.cn", forHTTPHeaderField: "Origin")
        req.setValue("https://pintia.cn/", forHTTPHeaderField: "Referer")
        if let login {
            req.httpMethod = "POST"
            req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(login)
        }
        let (data, response) = try await HTTPTransport().bounded(req, limit: HTTPTransport.pageLimit, using: session)
        guard let http = response as? HTTPURLResponse else { throw PTAError.requestFailed }
        let decoder = JSONDecoder()
        let code = (try? decoder.decode(Failure.self, from: data))?.error.code
        if code == "GATEWAY_WRONG_CAPTCHA" { throw PTAError.captchaRequired }
        if http.statusCode == 401 || code == "USER_NOT_LOGGED_IN" || code == "USER_NOT_FOUND" {
            throw login == nil ? PTAError.loginRequired : PTAError.loginRejected
        }
        guard (200..<300).contains(http.statusCode), code == nil else {
            if login != nil, code != nil, (400..<500).contains(http.statusCode) { throw PTAError.loginRejected }
            throw PTAError.requestFailed
        }
        return try (login == nil ? WUSTOperation.ptaTasks : .ptaLogin).decode(T.self, from: data)
    }
    private struct Failure: Decodable {
        struct Detail: Decodable { let code: String }
        let error: Detail
    }
}
