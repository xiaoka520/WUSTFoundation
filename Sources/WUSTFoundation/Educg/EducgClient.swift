import Foundation
import SwiftSoup
/// 希冀会话或课程任务页面读取失败。
public enum EducgError: Error, LocalizedError, Sendable {
    /// 请重新登录希冀。
    case loginRequired
    /// 无法识别希冀任务页面。
    case invalidPage
    /// 希冀页面请求未成功。
    case requestFailed
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .loginRequired: "请重新登录希冀。"
        case .invalidPage: "无法识别希冀任务页面。"
        case .requestFailed: "希冀页面请求未成功。"
        }
    }
}
/// 恢复希冀登录用的敏感会话数据，应按账号隔离保存。
public struct EducgSessionSnapshot: Codable, Sendable {
    struct Cookie: Codable, Sendable {
        let name: String
        let value: String
        let path: String
        let expires: Date?
        init?(_ cookie: HTTPCookie) {
            guard ["course.educg.net", ".course.educg.net", ".educg.net"].contains(cookie.domain.lowercased())
            else { return nil }
            name = cookie.name
            value = cookie.value
            path = cookie.path
            expires = cookie.expiresDate
        }
        var restored: HTTPCookie? {
            guard expires.map({ $0 > Date() }) ?? true else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .path: path, .secure: "TRUE", .domain: "course.educg.net"
            ]
            if let expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }
    }
    /// 当前流程使用的账号，禁止写入日志。
    public let account: String?
    let cookies: [Cookie]
}
private final class EducgRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.httpMethod == "GET" && request.url.map(EducgClient.allowed) == true ? request : nil)
    }
}
/// 通过同一希冀会话读取任务并导出恢复数据。
public final class EducgClient: Sendable {
    static let loginURL = URL(string: "https://course.educg.net/indexcs/simple.jsp")!
    static let homeURL = URL(string: "https://course.educg.net/main.jsp")!
    let session: URLSession
    /// 当前流程使用的账号，禁止写入日志。
    public let account: String?
    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "course.educg.net" && (url.port ?? 443) == 443
            && url.user == nil && url.password == nil
    }
    init(cookies: [HTTPCookie], account: String? = nil) {
        self.account = account
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        for cookie in cookies {
            if let scoped = EducgSessionSnapshot.Cookie(cookie)?.restored {
                configuration.httpCookieStorage?.setCookie(scoped)
            }
        }
        session = URLSession(configuration: configuration, delegate: EducgRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    /// 导出当前账号的会话快照，应隔离保存并避免将内容写入日志。
    public func sessionSnapshot() -> EducgSessionSnapshot {
        let cookies = session.configuration.httpCookieStorage?.cookies ?? []
        return EducgSessionSnapshot(account: account, cookies: cookies.compactMap(EducgSessionSnapshot.Cookie.init))
    }
    /// 验证已有快照并恢复客户端，返回空值时需重新登录。
    public static func restoreSession(_ snapshot: EducgSessionSnapshot) async throws -> EducgClient? {
        do { return try await restoreSessionCore(snapshot) }
        catch { throw WUSTOperation.educgLogin.outward(error) }
    }

    static func restoreSessionCore(_ snapshot: EducgSessionSnapshot) async throws -> EducgClient? {
        let cookies = snapshot.cookies.compactMap(\.restored)
        guard !cookies.isEmpty else { return nil }
        let client = EducgClient(cookies: cookies, account: snapshot.account)
        do {
            _ = try await client.home()
            return client
        } catch EducgError.loginRequired { return nil }
    }
    private func page(_ url: URL) async throws -> Document {
        guard Self.allowed(url) else { throw EducgError.invalidPage }
        var request = URLRequest(url: url)
        if url != Self.homeURL {
            request.setValue(Self.homeURL.absoluteString, forHTTPHeaderField: "Referer")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session)
        guard let http = response as? HTTPURLResponse, let final = http.url, Self.allowed(final)
        else { throw EducgError.requestFailed }
        if http.statusCode == 401 || final.path == Self.loginURL.path { throw EducgError.loginRequired }
        if url != Self.homeURL, final.path != url.path {
            if final.path == Self.homeURL.path { throw EducgError.loginRequired }
            throw EducgError.invalidPage
        }
        guard http.statusCode == 200, let html = String(data: data, encoding: .utf8)
        else { throw EducgError.requestFailed }
        if final.path == Self.homeURL.path, data.isEmpty,
           let header = http.value(forHTTPHeaderField: "Set-Cookie"),
           HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: final)
            .contains(where: { $0.name == "educg_session" }) {
            throw EducgError.loginRequired
        }
        let doc = try SwiftSoup.parse(html, final.absoluteString)
        if try doc.select("form[name=loginForm], input[name=captchaCode]").first() != nil {
            throw EducgError.loginRequired
        }
        return doc
    }
    /// 从课程首页和动态面板读取当前课程任务。
    public func fetchCourseTasks() async throws -> [EducgTask] {
        do { return try await fetchCourseTasksCore() }
        catch { throw WUSTOperation.educgTasks.outward(error) }
    }

    func fetchCourseTasksCore() async throws -> [EducgTask] {
        let doc = try await home()
        return try await EducgHome.tasks(in: doc, now: Date()) { [self] path, now in
            let fragment = try await page(Self.homeURL.deletingLastPathComponent().appendingPathComponent(path))
            return try EducgHome.parse(fragment, now: now)
        }
    }
    func validateSession() async throws { _ = try await home() }
    private func home() async throws -> Document {
        let doc = try await page(Self.homeURL)
        guard try doc.select("a[href*=redirect.jsp]").contains(where: { try $0.text() == "首页" })
        else { throw EducgError.invalidPage }
        return doc
    }
}
