import Foundation
import CommonCrypto

public enum ZhihuishuLoginError: Error, Sendable, Equatable, LocalizedError {
    case invalidInput, operationInProgress
    case invalidResponse, schoolUnavailable, encryptionFailed, additionalVerificationRequired
    case unexpectedStatusCode(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidInput: "智慧树会话与当前学号不匹配。"
        case .operationInProgress: "登录正在进行，请稍候。"
        case .schoolUnavailable: "未能确认武汉科技大学的智慧树登录入口。"
        case .encryptionFailed, .invalidResponse: "智慧树登录响应异常，请重试或使用官方网页登录。"
        case .additionalVerificationRequired: "智慧树要求补充验证或账号信息，请在官方网页登录中继续。"
        case .unexpectedStatusCode(let code): "智慧树服务暂不可用（HTTP \(code)）。"
        }
    }
}

/// Isolated platform session issued by WUSTLoginClient after school SSO or verified restoration.
public actor ZhihuishuSchoolSession {
    public nonisolated let studentID: String
    private let configuration: URLSessionConfiguration
    private var session: URLSession
    private var busy = false
    private var version = 0
    // A restore or snapshot immediately preceding a course read already checked isLogin.
    private var courseVerification: TimeInterval?
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let loginURL = URL(string: "https://login.zhihuishu.com/?origin=zhs")!
    static let statusURL = URL(string: "https://user.zhihuishu.com/zhsuser/login/isLogin")!

    init(studentID: String, sessionConfiguration: URLSessionConfiguration = .ephemeral) throws {
        let account = studentID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw ZhihuishuLoginError.invalidInput }
        self.studentID = account
        configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
        session = Self.makeSession(configuration)
    }

    deinit { session.invalidateAndCancel() }

    func signInThroughSchool(_ school: URLSession, loginUserAgent: String? = nil) async throws {
        let generation = version
        let credential = try await ZhihuishuSchoolSSO.exchange(studentID: studentID, school: school, candidate: session, loginUserAgent: loginUserAgent)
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
    func restoreSession(_ snapshot: ZhihuishuSessionSnapshot) async throws -> Bool {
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

    func isLoggedIn() async throws -> Bool {
        courseVerification = nil
        let generation = version
        let result: StatusResponse = try await decode(Self.request(Self.statusURL))
        try check(generation)
        return result.rt
    }

    private func withAuthenticatedSession<Value: Sendable>(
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
        version += 1
        session.invalidateAndCancel()
        session = Self.makeSession(configuration)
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
