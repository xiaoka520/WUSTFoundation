import Foundation
extension WUSTLoginClient {
    /// 通过当前账号准备雨课堂会话，使用返回对象检查登录状态。
    public func prepareYuketangSession() async throws -> YuketangSession {
        do { return try await prepareYuketangSessionCore() }
        catch { throw WUSTOperation.yuketangLogin.outward(error) }
    }

    func prepareYuketangSessionCore() async throws -> YuketangSession {
        let studentID = username
        let agent = sessions.loginUserAgent
        return try await withSchoolSessionCore { school in
            let platform = YuketangSession(studentID: studentID)
            try await platform.signIn(using: school, agent: agent)
            return platform
        }
    }
}
/// 雨课堂登录回调、会话或账号校验失败。
public enum YuketangError: LocalizedError, Sendable {
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .schoolLoginRequired: "学校统一认证需要登录。"
        case .invalidCallback: "雨课堂登录跳转地址无效。"
        case .platformLoginRequired: "雨课堂会话未建立。"
        case .accountMismatch: "雨课堂账号与当前学号不一致。"
        }
    }
    /// 学校统一认证需要登录。
    case schoolLoginRequired
    /// 雨课堂登录跳转地址无效。
    case invalidCallback
    /// 雨课堂会话未建立。
    case platformLoginRequired
    /// 雨课堂账号与当前学号不一致。
    case accountMismatch
}
/// 当前学生在雨课堂站点上的已建立会话。
public actor YuketangSession {
    /// 校园账号对应的学号，禁止写入日志。
    public nonisolated let studentID: String
    private let session = URLSession(configuration: .ephemeral)
    fileprivate init(studentID: String) { self.studentID = studentID }
    deinit { session.invalidateAndCancel() }
    private static let endpoint = "://wust.yuketang.cn/edu_admin/university_cas_login/2783/"
    private static let service = "http" + endpoint
    private static let profile = URL(string: "https://wust.yuketang.cn/edu_admin/get_user_basic_info/")!
    static func callback(_ location: String) throws -> URL {
        guard var parts = URLComponents(string: location),
              let items = parts.queryItems, items.count == 1, items[0].name == "ticket",
              let ticket = items[0].value, !ticket.isEmpty else { throw YuketangError.invalidCallback }
        let query = parts.percentEncodedQuery
        parts.query = nil
        guard parts.string == service || parts.string == "https" + endpoint else {
            throw YuketangError.invalidCallback
        }
        parts.scheme = "https"
        parts.percentEncodedQuery = query
        guard let url = parts.url else { throw YuketangError.invalidCallback }
        return url
    }
    fileprivate func signIn(using school: URLSession, agent: String?) async throws {
        var cas = URLComponents(string: "https://auth.wust.edu.cn/authserver/login")!
        cas.queryItems = [URLQueryItem(name: "service", value: Self.service)]
        var request = URLRequest(url: cas.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        let response = try await HTTPTransport().send(request, using: school, redirect: .reject, maximumResponseBytes: 2_000_000)
        if response.http.statusCode == 200 {
            try ParsingDiagnostics.inspectPage(response.data)
            try AuthServerNavigation.checkGateway(data: response.data, url: response.url)
            guard case .form = try AuthServerNavigation.loginPage(in: response.data) else { throw WUSTOperation.yuketangLogin.issue(.unexpectedContent, "loginPage") }
            throw YuketangError.schoolLoginRequired
        }
        guard response.http.statusCode < 400 else { throw HTTPError.unacceptableStatus(response.http.statusCode) }
        guard [302, 303].contains(response.http.statusCode),
              let location = response.http.value(forHTTPHeaderField: "Location") else {
            throw WUSTOperation.yuketangLogin.issue(.missing, "location")
        }
        let callback = try Self.callback(location)
        let landing = try await HTTPTransport().send(URLRequest(url: callback), using: session, redirect: .reject, maximumResponseBytes: 2_000_000)
        guard [200, 302, 303].contains(landing.http.statusCode) else { throw HTTPError.unacceptableStatus(landing.http.statusCode) }
        try ParsingDiagnostics.inspectPage(landing.data)
        guard try await isLoggedIn() else { throw YuketangError.platformLoginRequired }
    }
    /// 检查当前站点会话是否仍然可用，网络失败会抛出错误。
    public func isLoggedIn() async throws -> Bool {
        do { return try await isLoggedInCore() }
        catch { throw WUSTOperation.yuketangProfile.outward(error) }
    }

    func isLoggedInCore() async throws -> Bool {
        let request = URLRequest(url: Self.profile, cachePolicy: .reloadIgnoringLocalCacheData)
        let result = try await HTTPTransport().send(request, using: session, redirect: .reject, maximumResponseBytes: 2_000_000)
        guard result.http.statusCode == 200 else { throw HTTPError.unacceptableStatus(result.http.statusCode) }
        return try Self.verify(result.data, studentID: studentID)
    }
    static func verify(_ data: Data, studentID: String) throws -> Bool {
        struct Profile: Decodable {
            let success: Bool
            let login_status: Bool
            struct User: Decodable { let user_number: WireText }
            let data: User?
            enum CodingKeys: String, CodingKey { case success, login_status, data }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                success = try fields.flag(forKey: .success)
                login_status = try fields.flag(forKey: .login_status)
                data = success && login_status ? try fields.decode(User.self, forKey: .data) : nil
            }
        }
        let profile = try WUSTOperation.yuketangProfile.decode(Profile.self, from: data)
        guard profile.login_status else { return false }
        guard profile.success else { throw WUSTOperation.yuketangProfile.issue(.inconsistent, "success") }
        guard let user = profile.data else { throw WUSTOperation.yuketangProfile.issue(.missing, "data") }
        let number = user.user_number.value
        guard !number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WUSTOperation.yuketangProfile.issue(.format, "data.user_number")
        }
        // Numeric wire IDs may match "123", never "00123".
        guard number == studentID else { throw YuketangError.accountMismatch }
        return true
    }
}
