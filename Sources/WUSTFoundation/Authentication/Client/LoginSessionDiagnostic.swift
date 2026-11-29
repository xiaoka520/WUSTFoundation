import Foundation

public struct LoginSessionDiagnostic: Sendable {
    public enum Stage: String, Sendable {
        case authenticationResponse
        case receivedCookies
        case copiedCookies
        case cookieReadBeforeValidation
        case cookieReadAfterValidation
        case sessionCheckRequest
        case sessionCheckResponse
        case studentInfoRequest
        case studentInfoResponse
    }

    public let stage: Stage
    public let statusCode: Int?
    public let host: String?
    public let path: String?
    public let cookieCount: Int
    public let studentInfoCookieCount: Int
    public var hasStudentInfoCookie: Bool { studentInfoCookieCount > 0 }

    static func record(_ stage: Stage, using session: URLSession, url: URL? = nil,
                       response: URLResponse? = nil,
                       diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) {
        guard diagnostics != nil else { return }
        record(stage, cookies: session.configuration.httpCookieStorage?.cookies ?? [],
               url: response?.url ?? url, status: (response as? HTTPURLResponse)?.statusCode,
               diagnostics: diagnostics)
    }

    static func record(_ stage: Stage, cookies: [HTTPCookie], url: URL? = nil, status: Int? = nil,
                       diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) {
        guard let diagnostics else { return }
        let storage = URLSessionConfiguration.ephemeral.httpCookieStorage
        for cookie in cookies { storage?.setCookie(cookie) }
        let target = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx")!
        diagnostics(LoginSessionDiagnostic(stage: stage, statusCode: status, host: url?.host,
                                          path: url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath }, cookieCount: cookies.count,
                                          studentInfoCookieCount: storage?.cookies(for: target)?.count ?? 0))
    }
}
