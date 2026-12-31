import Foundation
/// 用于恢复 WE Learn 账号会话的敏感信息。
public struct WeLearnSessionSnapshot: Codable, Sendable, Equatable {
    let account: String
    let cookies: [Cookie]
    struct Cookie: Codable, Sendable, Equatable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expires: Date?
        init?(_ cookie: HTTPCookie) {
            guard Self.allowed(cookie.domain) else { return nil }
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            path = cookie.path
            expires = cookie.expiresDate
        }
        static func isSSO(_ cookie: HTTPCookie) -> Bool {
            ["sso.sflep.com", ".sso.sflep.com", ".sflep.com"].contains(cookie.domain.lowercased())
        }
        private static func allowed(_ domain: String) -> Bool {
            ["welearn.sflep.com", ".welearn.sflep.com", "sso.sflep.com", ".sso.sflep.com", ".sflep.com"]
                .contains(domain.lowercased())
        }
        func makeCookie(now: Date) -> HTTPCookie? {
            guard Self.allowed(domain), expires.map({ $0 > now }) ?? true else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE"
            ]
            if let expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }
    }
}
