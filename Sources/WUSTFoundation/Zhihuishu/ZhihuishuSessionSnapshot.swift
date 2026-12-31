import Foundation
/// 包含学生标识的会话快照，恢复前需核对账号。
public struct ZhihuishuSessionSnapshot: Codable, Sendable {
    /// 校园账号对应的学号，禁止写入日志。
    public let studentID: String
    let cookies: [Cookie]
    struct Cookie: Codable, Sendable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expires: Date?
        let secure: Bool
        init(_ cookie: HTTPCookie) {
            name = cookie.name; value = cookie.value; domain = cookie.domain
            path = cookie.path; expires = cookie.expiresDate; secure = cookie.isSecure
        }
        func makeCookie(now: Date) -> HTTPCookie? {
            guard expires.map({ $0 > now }) ?? true else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path
            ]
            if secure { properties[.secure] = "TRUE" }
            if let expires { properties[.expires] = expires }
            guard let cookie = HTTPCookie(properties: properties),
                  ZhihuishuSchoolSession.isZhihuishuCookie(cookie) else { return nil }
            return cookie
        }
    }
}
