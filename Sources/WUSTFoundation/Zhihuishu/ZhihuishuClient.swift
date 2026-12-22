import Foundation
import CommonCrypto

public enum ZhihuishuLoginError: Error, Sendable, Equatable, LocalizedError {
    case invalidInput, invalidCredentials, termsNotAccepted, verificationExpired, operationInProgress
    case invalidResponse, schoolUnavailable, encryptionFailed, additionalVerificationRequired
    case unexpectedStatusCode(Int), rejected(Int)
    case schoolChanged

    public var errorDescription: String? {
        switch self {
        case .invalidInput: "请输入智慧树学号和密码。"
        case .invalidCredentials: "智慧树学号或密码错误，请检查后重试。"
        case .termsNotAccepted: "请先阅读并同意智慧树的用户协议和隐私政策。"
        case .verificationExpired: "人机验证已过期，请重新验证。"
        case .operationInProgress: "登录正在进行，请稍候。"
        case .schoolChanged: "智慧树学校编号已更新，请重新完成验证。"
        case .schoolUnavailable: "未能确认武汉科技大学的智慧树登录入口。"
        case .encryptionFailed, .invalidResponse: "智慧树登录响应异常，请重试或使用官方网页登录。"
        case .additionalVerificationRequired: "智慧树要求补充验证或账号信息，请在官方网页登录中继续。"
        case .unexpectedStatusCode(let code): "智慧树服务暂不可用（HTTP \(code)）。"
        case .rejected(let code): "智慧树未接受本次登录，请检查账号密码或使用官方网页登录（代码 \(code)）。"
        }
    }
}

/// Opaque, short-lived result produced by the user-operated official CAPTCHA component.
public struct ZhihuishuCaptchaResult: Sendable {
    let id: UUID
    let validation: String
    let createdAt: Date
    let cookies: [HTTPCookie]
    init(validation: String, cookies: [HTTPCookie] = [], createdAt: Date = Date()) {
        id = UUID(); self.validation = validation; self.cookies = cookies; self.createdAt = createdAt
    }
}

/// Independent third-party login session. Does not read school cookies or persist passwords.
public actor ZhihuishuClient {
    public nonisolated let studentID: String
    private let configuration: URLSessionConfiguration
    private var session: URLSession
    static let schoolKey = "WUSTFoundation.Zhihuishu.confirmedSchoolID"
    private let defaults: UserDefaults
    private var pendingManualSchool: Int?
    private var busy = false
    private var version = 0
    // A restore or snapshot immediately preceding a course read already checked isLogin.
    private var courseVerification: TimeInterval?
    private var consumed = Set<UUID>()
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let loginURL = URL(string: "https://login.zhihuishu.com/?origin=zhs")!
    static let statusURL = URL(string: "https://user.zhihuishu.com/zhsuser/login/isLogin")!

    public init(studentID: String, sessionConfiguration: URLSessionConfiguration = .ephemeral) throws {
        try self.init(studentID: studentID, sessionConfiguration: sessionConfiguration, defaultsSuite: nil)
    }

    init(studentID: String, sessionConfiguration: URLSessionConfiguration, defaultsSuite: String?) throws {
        defaults = defaultsSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let account = studentID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw ZhihuishuLoginError.invalidInput }
        self.studentID = account
        configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
        session = Self.makeSession(configuration)
    }

    deinit { session.invalidateAndCancel() }

    /// The caller must obtain explicit consent before sending credentials to Zhihuishu.
    /// A successful CAPTCHA alone is never considered a successful account login.
    /// On schoolChanged, call again on this client with a fresh verification for the one allowed retry.
    public func login(password: String, verification: ZhihuishuCaptchaResult,
                      hasAcceptedTerms: Bool) async throws {
        try Task.checkCancellation()
        guard !busy else { throw ZhihuishuLoginError.operationInProgress }
        busy = true
        defer { busy = false }
        guard hasAcceptedTerms else { throw ZhihuishuLoginError.termsNotAccepted }
        let pending = pendingManualSchool
        pendingManualSchool = nil
        if let replacement = try await performLogin(password: password, verification: verification, replacement: pending) {
            pendingManualSchool = replacement
            throw ZhihuishuLoginError.schoolChanged
        }
    }

    #if os(macOS) || os(iOS)
    /// Obtains official verification in a background WebView, then completes and confirms login.
    /// Requires an active foreground App window (or an AppKit event loop on macOS). Only a confirmed change of school ID can trigger one fresh verification.
    public func loginAutomatically(password: String, hasAcceptedTerms: Bool) async throws {
        try await loginAutomatically(password: password, hasAcceptedTerms: hasAcceptedTerms, verificationProvider: {
            let runner = await ZhihuishuAutomaticCaptcha()
            return try await runner.solve()
        })
    }
    #endif

    func loginAutomatically(password: String, hasAcceptedTerms: Bool,
                            verificationProvider: @Sendable () async throws -> ZhihuishuCaptchaResult) async throws {
        try Task.checkCancellation()
        guard !busy else { throw ZhihuishuLoginError.operationInProgress }
        guard hasAcceptedTerms else { throw ZhihuishuLoginError.termsNotAccepted }
        guard !password.isEmpty else { throw ZhihuishuLoginError.invalidInput }
        busy = true
        defer { busy = false }
        let generation = version
        let verification = try await verificationProvider()
        try check(generation)
        pendingManualSchool = nil
        if let replacement = try await performLogin(password: password, verification: verification, replacement: nil) {
            try check(generation)
            let fresh = try await verificationProvider()
            try check(generation)
            _ = try await performLogin(password: password, verification: fresh, replacement: replacement)
        }
    }

    private func performLogin(password: String, verification: ZhihuishuCaptchaResult,
                              replacement: Int?) async throws -> Int? {
        try Task.checkCancellation()
        guard !password.isEmpty, !verification.validation.isEmpty else { throw ZhihuishuLoginError.invalidInput }
        courseVerification = nil
        let age = Date().timeIntervalSince(verification.createdAt)
        guard age >= 0, age < 120, !consumed.contains(verification.id) else { throw ZhihuishuLoginError.verificationExpired }
        let generation = version
        consumed.insert(verification.id)
        for cookie in verification.cookies where Self.isZhihuishuCookie(cookie) {
            session.configuration.httpCookieStorage?.setCookie(cookie)
        }
        let stored = defaults.integer(forKey: Self.schoolKey)
        let schoolID = replacement ?? (stored > 0 ? stored : 843)
        let payload = Payload(code: studentID, password: password, schoolId: schoolID,
                              validate: verification.validation)
        let encrypted = try Self.encrypt(JSONEncoder().encode(payload))
        var loginRequest = Self.request(URL(string: "https://user.zhihuishu.com/zhsuser/login/code")!)
        loginRequest.httpMethod = "POST"
        loginRequest.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        // Axios serializes the encrypted string as a JSON string, rather than a JSON object.
        loginRequest.httpBody = try JSONEncoder().encode(encrypted)
        let result: LoginResponse = try await decode(loginRequest)
        try check(generation)
        guard result.status == 1 else {
            if [-3, -4].contains(result.status) { throw ZhihuishuLoginError.invalidCredentials }
            if [-5, -7, -13].contains(result.status) { throw ZhihuishuLoginError.additionalVerificationRequired }
            if result.invalidSchool {
                guard replacement == nil else { throw ZhihuishuLoginError.schoolUnavailable }
                return try await updatedSchoolID(rejected: schoolID, generation: generation)
            }
            throw ZhihuishuLoginError.rejected(result.status)
        }
        guard let password = result.rt?.pwd, !password.isEmpty else {
            throw ZhihuishuLoginError.additionalVerificationRequired
        }
        // Match the official login center's institution selection before passport SSO.
        if let key = result.rt?.uuid ?? result.rt?.cacheId, !key.isEmpty {
            var selection = URLComponents(string: "https://user.zhihuishu.com")!
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
            guard let encoded = key.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw ZhihuishuLoginError.invalidResponse
            }
            selection.percentEncodedPath = "/zhsuser/login/selectSchool/" + encoded
            selection.queryItems = [URLQueryItem(name: "schoolId", value: String(schoolID))]
            guard let url = selection.url else { throw ZhihuishuLoginError.invalidResponse }
            let (_, response) = try await session.data(for: Self.request(url), delegate: ZhihuishuRedirectPolicy())
            try check(generation)
            guard let response = response as? HTTPURLResponse, response.url == url else {
                throw ZhihuishuLoginError.invalidResponse
            }
            guard response.statusCode == 200 else { throw ZhihuishuLoginError.unexpectedStatusCode(response.statusCode) }
        }
        try await completePassport(password, generation: generation)
        if let replacement { defaults.set(replacement, forKey: Self.schoolKey) }
        return nil
    }

    // Called only on the fresh client created by WUSTLoginClient.
    func signInThroughSchool(_ school: URLSession, submit: ZhihuishuSchoolSSO.Submit? = nil) async throws {
        let generation = version
        let credential = try await ZhihuishuSchoolSSO.exchange(studentID: studentID, school: school, candidate: session, submit: submit)
        try check(generation)
        try await completePassport(credential, generation: generation)
        courseVerification = ProcessInfo.processInfo.systemUptime
    }

    private func completePassport(_ password: String, generation: Int) async throws {
        var passport = URLComponents(string: "https://passport.zhihuishu.com/login")!
        passport.queryItems = [URLQueryItem(name: "pwd", value: password),
            URLQueryItem(name: "service", value: "https://cloudapi.polymas.com/oauth/login/ssoLogin?redirect=https%3A%2F%2Fwww.zhihuishu.com")]
        guard let url = passport.url else { throw ZhihuishuLoginError.invalidResponse }
        let (_, response) = try await session.data(for: Self.request(url), delegate: ZhihuishuRedirectPolicy())
        try check(generation)
        guard let response = response as? HTTPURLResponse else { throw ZhihuishuLoginError.invalidResponse }
        guard response.statusCode == 200 else { throw ZhihuishuLoginError.unexpectedStatusCode(response.statusCode) }
        guard try await isLoggedIn() else { throw ZhihuishuLoginError.additionalVerificationRequired }
        try check(generation)
    }

    private func updatedSchoolID(rejected: Int, generation: Int) async throws -> Int {
        let schoolURL = URL(string: "https://user.zhihuishu.com/zhsuser/certify/getAllSchool")!
        var schoolRequest = Self.request(schoolURL)
        schoolRequest.httpMethod = "POST"
        schoolRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        schoolRequest.httpBody = Data()
        let schools: SchoolList = try await decode(schoolRequest)
        try check(generation)
        let matches = schools.listSchool.filter { $0.name == "武汉科技大学" }
        guard matches.count == 1, let id = matches.first?.schoolId, id > 0, id != rejected else {
            throw ZhihuishuLoginError.schoolUnavailable
        }
        return id
    }

    /// Exports an authenticated session for caller-owned secure storage.
    public func sessionSnapshot() async throws -> ZhihuishuSessionSnapshot {
        guard !busy else { throw ZhihuishuLoginError.operationInProgress }
        busy = true
        defer { busy = false }
        let generation = version
        guard try await isLoggedIn() else { throw ZhihuishuLoginError.additionalVerificationRequired }
        try check(generation)
        let cookies = (session.configuration.httpCookieStorage?.cookies ?? [])
            .filter(Self.isZhihuishuCookie).map(ZhihuishuSessionSnapshot.Cookie.init)
        courseVerification = ProcessInfo.processInfo.systemUptime
        return ZhihuishuSessionSnapshot(studentID: studentID, cookies: cookies)
    }

    /// No password submission or CAPTCHA interaction. Adopts only a server-confirmed candidate.
    /// False means the saved session is unusable; transport errors propagate without erasing it.
    public func restoreSession(_ snapshot: ZhihuishuSessionSnapshot) async throws -> Bool {
        try Task.checkCancellation()
        guard !busy else { throw ZhihuishuLoginError.operationInProgress }
        guard snapshot.studentID == studentID else { throw ZhihuishuLoginError.invalidInput }
        busy = true
        defer { busy = false }
        let generation = version
        let candidate = Self.makeSession(configuration)
        var adopted = false
        defer { if !adopted { candidate.invalidateAndCancel() } }
        let cookies = snapshot.cookies.compactMap { $0.makeCookie(now: Date()) }
        guard !cookies.isEmpty else { return false }
        for cookie in cookies { candidate.configuration.httpCookieStorage?.setCookie(cookie) }
        let request = Self.request(Self.statusURL)
        let (data, response) = try await candidate.data(for: request, delegate: ZhihuishuRedirectPolicy())
        try check(generation)
        guard let response = response as? HTTPURLResponse, response.url == request.url,
              data.count < 8_000_000 else { throw ZhihuishuLoginError.invalidResponse }
        guard response.statusCode == 200 else { throw ZhihuishuLoginError.unexpectedStatusCode(response.statusCode) }
        guard let result = try? JSONDecoder().decode(StatusResponse.self, from: data) else {
            throw ZhihuishuLoginError.invalidResponse
        }
        guard result.rt else { return false }
        session.invalidateAndCancel()
        session = candidate
        courseVerification = ProcessInfo.processInfo.systemUptime
        adopted = true
        consumed.removeAll()
        return true
    }

    func withCourseSession<Value: Sendable>(
        perform: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        guard !busy else { throw ZhihuishuLoginError.operationInProgress }
        let verified = courseVerification
        courseVerification = nil
        guard let verified, ProcessInfo.processInfo.systemUptime - verified < 5 else {
            return try await withAuthenticatedSession(perform: perform)
        }
        let generation = version
        try check(generation)
        let value = try await perform(session)
        try check(generation)
        return value
    }

    public func isLoggedIn() async throws -> Bool {
        courseVerification = nil
        let generation = version
        let result: StatusResponse = try await decode(Self.request(Self.statusURL))
        try check(generation)
        return result.rt
    }

    /// Runs a caller-owned request with this verified, isolated session. Do not retain the session.
    public func withAuthenticatedSession<Value: Sendable>(
        perform: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        guard !busy else { throw ZhihuishuLoginError.operationInProgress }
        let generation = version
        guard try await isLoggedIn() else { throw ZhihuishuLoginError.additionalVerificationRequired }
        try check(generation)
        let value = try await perform(session)
        try check(generation)
        return value
    }

    public func logout() {
        courseVerification = nil
        pendingManualSchool = nil
        version += 1
        session.invalidateAndCancel()
        session = Self.makeSession(configuration)
        consumed.removeAll()
    }

    private func check(_ generation: Int) throws {
        try Task.checkCancellation()
        guard generation == version else { throw CancellationError() }
    }

    private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request, delegate: ZhihuishuRedirectPolicy())
        guard let response = response as? HTTPURLResponse, response.url == request.url, data.count < 8_000_000 else {
            throw ZhihuishuLoginError.invalidResponse
        }
        guard response.statusCode == 200 else { throw ZhihuishuLoginError.unexpectedStatusCode(response.statusCode) }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw ZhihuishuLoginError.invalidResponse }
    }

    private static func makeSession(_ source: URLSessionConfiguration) -> URLSession {
        let config = (source.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        config.urlCredentialStorage = nil
        config.urlCache = nil
        var headers = config.httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = userAgent
        config.httpAdditionalHeaders = headers
        return URLSession(configuration: config)
    }
    static func isZhihuishuCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return domain == "zhihuishu.com" || domain.hasSuffix(".zhihuishu.com")
    }
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://login.zhihuishu.com", forHTTPHeaderField: "Origin")
        request.setValue(loginURL.absoluteString, forHTTPHeaderField: "Referer")
        return request
    }
    static func encrypt(_ plaintext: Data) throws -> String {
        // Public constants from the official login-center request interceptor (not user secrets).
        try encrypt(plaintext, key: Array("bdas85990328dfpl".utf8), iv: Array("563216db1e1744c7".utf8))
    }

    static func encrypt(_ plaintext: Data, key: [UInt8], iv: [UInt8]) throws -> String {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { throw ZhihuishuLoginError.encryptionFailed }
        var output = [UInt8](repeating: 0, count: plaintext.count + kCCBlockSizeAES128)
        var count = 0
        let status = key.withUnsafeBytes { key in iv.withUnsafeBytes { iv in
            plaintext.withUnsafeBytes { input in output.withUnsafeMutableBytes { output in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        key.baseAddress, key.count, iv.baseAddress, input.baseAddress, input.count,
                        output.baseAddress, output.count, &count)
            }}
        }}
        guard status == kCCSuccess else { throw ZhihuishuLoginError.encryptionFailed }
        return Data(output.prefix(count)).base64EncodedString()
    }
    private struct Payload: Encodable { let code: String; let password: String; let schoolId: Int; let validate: String }
    private struct SchoolList: Decodable { let listSchool: [School] }
    private struct School: Decodable { let schoolId: Int; let name: String }
    private struct LoginResponse: Decodable {
        let status: Int
        let rt: LoginData?
        let invalidSchool: Bool
        struct LoginData: Decodable { let pwd: String?; let uuid: String?; let cacheId: String? }
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            status = try values.decode(Int.self, forKey: .status)
            // Only explicit school errors qualify. Status -12 requires additional verification.
            let message = (try? values.decode(String.self, forKey: .msg))?
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!")))
                .lowercased()
            invalidSchool = status != -12 && ["学校不存在", "学校id无效", "学校id不存在", "学校id错误",
                "学校编号无效", "学校编号不存在", "无效的学校id"].contains(message ?? "")
            rt = status == 1 ? try values.decodeIfPresent(LoginData.self, forKey: .rt) : nil
        }
        private enum CodingKeys: String, CodingKey { case status, rt, msg }
    }
    private struct StatusResponse: Decodable { let rt: Bool }
}

private final class ZhihuishuRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let hosts = ["user.zhihuishu.com", "login.zhihuishu.com", "passport.zhihuishu.com", "cloudapi.polymas.com", "www.zhihuishu.com"]
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, hosts.contains(url.host ?? ""),
              request.httpMethod == "GET" || request.httpMethod == "HEAD" else { completionHandler(nil); return }
        completionHandler(request)
    }
}
