import Foundation
/// 消息列表认证、分页或通知解析失败的原因。
public enum ChaoxingInboxError: Error, Equatable, LocalizedError {
    /// 超星返回了登录页面，请重新登录。
    case loginForm
    /// 超星登录会话未建立或已失效。
    case authenticationRequired
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 消息列表响应异常，关联值指定失败的结构。
    case response(ChaoxingInboxResponseIssue)
    /// 超星拒绝了通知查询。
    case rejected
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .loginForm: return "超星返回了登录页面，请重新登录。"
        case .authenticationRequired: return "超星登录会话未建立或已失效。"
        case .unexpectedStatusCode(let status): return "超星请求失败（HTTP \(status)）。"
        case .rejected: return "超星拒绝了通知查询。"
        case .response(let issue):
            let reason = switch issue.reason {
            case .html: "返回了网页"
            case .invalidJSON: "无法解析 JSON"
            case .invalidRoot: "响应结构无效"
            case .missingStatus: "缺少请求状态"
            case .invalidStatus: "请求状态无效"
            case .invalidNotices: "通知数据无效"
            case .invalidList: "通知列表格式无效"
            case .invalidRow: "通知条目格式无效"
            case .missingCursor: "缺少下一页标识"
            case .invalidCursor: "下一页标识无效"
            case .repeatedCursor: "下一页标识重复"
            }
            return "超星通知第 \(issue.page) 页\(reason)（HTTP \(issue.httpStatus)）。"
        }
    }
}
/// 已读取的作业通知以及可能导致结果不完整的原因。
public struct ChaoxingAssignmentResult: Sendable, Equatable {
    /// 本次查询返回的通知。
    public let notices: [ChaoxingAssignmentNotice]
    /// 结果无法确认完整时的原因。
    public let incompleteReason: ChaoxingInboxResponseIssue?
}
extension WUSTLoginClient {
    /// 使用已有校园会话为超星准备站点登录。
    public func prepareChaoxingSession() async throws {
        do { return try await prepareChaoxingSessionCore() }
        catch { throw WUSTOperation.inbox.outward(error) }
    }

    func prepareChaoxingSessionCore() async throws {
        try await withSiteSession { session in
            _ = try await ChaoxingInbox().send(URLRequest(url: ChaoxingInbox.entry), using: session)
        }
    }
    /// 查询作业消息通知，课程待办请使用课程任务查询。
    public func fetchChaoxingAssignmentNotices(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> [ChaoxingAssignmentNotice] {
        do { return try await fetchChaoxingAssignmentNoticesCore(renewSession: renewSession) }
        catch { throw WUSTOperation.inbox.outward(error) }
    }

    func fetchChaoxingAssignmentNoticesCore(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> [ChaoxingAssignmentNotice] {
        try await siteRead(.chaoxing, renew: renewSession) { try await $0.fetchChaoxingAssignmentNotices() }
    }
    /// 查询作业消息通知，课程待办请使用课程任务查询。
    public func fetchChaoxingAssignmentNotices() async throws -> [ChaoxingAssignmentNotice] {
        do { return try await fetchChaoxingAssignmentNoticesCore() }
        catch { throw WUSTOperation.inbox.outward(error) }
    }

    func fetchChaoxingAssignmentNoticesCore() async throws -> [ChaoxingAssignmentNotice] {
        let result = try await fetchChaoxingAssignmentResult()
        if let issue = result.incompleteReason { throw ChaoxingInboxError.response(issue) }
        return result.notices
    }
    /// 查询作业通知并保留列表不完整的原因。
    public func fetchChaoxingAssignmentResult() async throws -> ChaoxingAssignmentResult {
        do { return try await fetchChaoxingAssignmentResultCore() }
        catch { throw WUSTOperation.inbox.outward(error) }
    }

    func fetchChaoxingAssignmentResultCore() async throws -> ChaoxingAssignmentResult {
        try await withSiteSession { session in
            try await ChaoxingInbox().fetch(using: session)
        }
    }
}
struct ChaoxingInbox {
    private enum Route: String, CaseIterable {
        case entry = "https://fysso.chaoxing.com/cassso/whkjdx"
        case fanyaSSO = "https://whkjdx1.fanya.chaoxing.com/sso/logindsso"
        case passport = "https://passport2.chaoxing.com/v2/loginfanya"
        case fanyaAuth = "https://whkjdx1.fanya.chaoxing.com/login/auth"
        case cookieBridge = "https://mh.chaoxing.com/cookie/cname"
        case home = "https://whkjdx.fanya.chaoxing.com/"
        case list = "https://notice.chaoxing.com/pc/notice/getNoticeList"
        var url: URL { URL(string: rawValue)! }
        static func match(_ url: URL) -> Route? {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme == "https", (parts.port ?? 443) == 443,
                  parts.user == nil, parts.password == nil, let host = parts.host else { return nil }
            let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
            return Route(rawValue: "https://\(host)\(path)")
        }
    }
    static let hosts = Set(Route.allCases.compactMap { $0.url.host })
    static let entry = Route.entry.url
    static let list = Route.list.url
    static func isSSOLanding(_ url: URL) -> Bool {
        switch Route.match(url) {
        case .entry, .fanyaSSO, .fanyaAuth, .cookieBridge, .home: true
        case .passport, .list, nil: false
        }
    }
    static func permitsRedirect(to url: URL) -> Bool {
        if url.host == "auth.wust.edu.cn" {
            return url.scheme == "https" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
        }
        return Route.match(url) != nil
    }
    static func copySessionCookies(from source: HTTPCookieStorage, to target: HTTPCookieStorage) {
        for route in Route.allCases {
            for cookie in source.cookies(for: route.url) ?? [] {
                target.setCookie(cookie)
            }
        }
    }
    static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value.isEmpty ? nil : value }
        return (value as? NSNumber)?.stringValue
    }
    func fetch(using session: URLSession) async throws -> ChaoxingAssignmentResult {
        var cursor = ""
        var cursors = Set<String>()
        var ids = Set<String>()
        var results = [ChaoxingAssignmentNotice]()
        var incompleteReason: ChaoxingInboxResponseIssue?
        var attemptedSSO = false
        while true {
            try Task.checkCancellation()
            let response: (data: Data, status: Int)
            do {
                response = try await requestPage(cursor, using: session)
            } catch ChaoxingInboxError.authenticationRequired where !attemptedSSO {
                attemptedSSO = true
                _ = try await send(URLRequest(url: Self.entry), using: session)
                continue
            }
            let page = try ChaoxingInboxPage(data: response.data, httpStatus: response.status,
                                             page: cursors.count + 1, seen: &cursors)
            if let issue = page.incompleteReason {
                incompleteReason = issue
                break
            }
            for row in page.rows {
                guard let notice = try ChaoxingAssignmentNotice(row: row) else { continue }
                if let id = notice.noticeID, !ids.insert(id).inserted { continue }
                results.append(notice)
            }
            guard let next = page.next else { break }
            cursor = next
        }
        let now = Date()
        return ChaoxingAssignmentResult(notices: results.filter { !$0.isExpired(at: now) }.sortedByDeadlineAndTitle(),
                                        incompleteReason: incompleteReason)
    }
    private func requestPage(_ cursor: String, using session: URLSession) async throws -> (data: Data, status: Int) {
        var request = URLRequest(url: Self.list, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://notice.chaoxing.com/pc/notice/myNotice", forHTTPHeaderField: "Referer")
        let value = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("type=0&notice_type=0&lastValue=\(value)&sort=0&folderUUID=&kw=&startTime=&endTime=&gKw=&gName=&year=&tag=&fidsCode=&filterSenderPuids=&filterTags=".utf8)
        return try await send(request, using: session)
    }
    func send(_ request: URLRequest, using session: URLSession) async throws -> (data: Data, status: Int) {
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session, delegate: InboxRedirects())
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            throw WUSTOperation.inbox.issue(.unexpectedContent, "http")
        }
        if request.url == Self.entry, http.statusCode == 200,
           url.scheme == "https", url.host == "auth.wust.edu.cn", (url.port ?? 443) == 443,
           url.path == "/authserver/login", case .form = try AuthServerNavigation.loginPage(in: data) {
            throw ChaoxingInboxError.loginForm
        }
        if [301, 302, 303, 307, 308, 401].contains(http.statusCode)
            || url.host == "auth.wust.edu.cn" || url.host == "passport2.chaoxing.com" {
            throw ChaoxingInboxError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw ChaoxingInboxError.unexpectedStatusCode(http.statusCode) }
        return (data, http.statusCode)
    }
}
private final class InboxRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, ChaoxingInbox.permitsRedirect(to: url) else {
            return completionHandler(nil)
        }
        if task.originalRequest?.url?.host == "notice.chaoxing.com" && url.host != "notice.chaoxing.com" {
            return completionHandler(nil)
        }
        completionHandler(request)
    }
}
