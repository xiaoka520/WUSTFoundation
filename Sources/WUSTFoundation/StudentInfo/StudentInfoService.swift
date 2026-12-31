import Foundation

/// 学籍信息请求或响应解码失败。
public enum StudentInfoServiceError: Error, LocalizedError {
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 无法解码学籍信息页面。
    case invalidEncoding
    /// 学籍信息查询地址无效。
    case invalidURL
    /// The teaching system answered with its sign-in page: the session is no longer valid.
    case authenticationRequired

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .unexpectedStatusCode(let status): "学籍信息查询失败（HTTP \(status)）。"
        case .invalidEncoding: "无法解码学籍信息页面。"
        case .invalidURL: "学籍信息查询地址无效。"
        case .authenticationRequired: "学籍信息查询需要有效的教务会话。"
        }
    }
}

/// 通过本科教务会话读取学籍资料。
public struct StudentInfoService: Sendable {
    
    /// 创建使用已有本科教务会话的学籍查询服务。
    public init() {}
    
    func makeRequest(url: URL, cookie: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        return request
    }

    func fetchHTML(url: URL, cookie: String, using session: URLSession, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> String {
        let request = makeRequest(url: url, cookie: cookie)
        LoginSessionDiagnostic.record(.studentInfoRequest, using: session, url: url, diagnostics: diagnostics)
        // Shares the teaching page rules (size limit, per-hop redirect check, sign-in page
        // detection) without ever calling back into the client's session logic.
        let page: TeachingPageLoader.Page
        do {
            page = try await TeachingPageLoader().fetch(request, using: session)
        } catch TeachingPageLoader.Failure.authenticationRequired {
            throw StudentInfoServiceError.authenticationRequired
        } catch let error as HTTPError {
            switch error {
            case .unacceptableStatus(let code): throw StudentInfoServiceError.unexpectedStatusCode(code)
            case .invalidEncoding: throw StudentInfoServiceError.invalidEncoding
            default: throw WUSTOperation.teaching.issue(.unexpectedContent, "studentRecord")
            }
        }
        LoginSessionDiagnostic.record(.studentInfoResponse, using: session, response: page.response,
                                      body: page.html.data(using: .utf8), diagnostics: diagnostics)
        return page.html
    }
    
    /// 使用同一账号的 Cookie 与教务会话读取学籍数据。
    public func fetchStudentInfo(cookie: String, using session: URLSession, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> StudentInfo {
        do { return try await fetchStudentInfoCore(cookie: cookie, using: session, diagnostics: diagnostics) }
        catch { throw WUSTOperation.teaching.outward(error) }
    }

    func fetchStudentInfoCore(cookie: String, using session: URLSession, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> StudentInfo {
        guard let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx") else {
            throw StudentInfoServiceError.invalidURL
        }
        let html = try await fetchHTML(
            url: url,
            cookie: cookie,
            using: session, diagnostics: diagnostics
        )
        return try StudentInfoParser().parse(from: html)
    }

}
