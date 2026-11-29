import Foundation
import SwiftSoup

/// Only emitted when the school's password-login response explicitly rejects the credentials.
/// A CAPTCHA failure, network error, account lock, or another authentication step is not this error.
public enum AuthServerCredentialError: Error, Sendable, Equatable, LocalizedError {
    case invalidCredentials

    public var errorDescription: String? { "账号或密码错误，请检查后重试。" }
}

enum AuthServerPasswordResponse {
    static func validate(data: Data, response: URLResponse, loginURL: URL, service: URL) throws {
        let response = try AuthServerLoginService.http(response)
        guard let url = response.url, url.scheme == "https" else { throw AuthServerLoginError.invalidResponse }
        if url.host == service.host {
            // Landing on the service host is necessary but not sufficient: the CAS ticket can be
            // refused after a successful authentication, and the teaching system then answers with
            // its anonymous landing page (HTTP 200) that navigates back to the authentication host.
            // Accepting that page as a completed login only defers the failure to the cookie read,
            // where it surfaces as `cookieMissing` and hides the real cause.
            if rejectsTicket(html: data, relativeTo: url) {
                throw AuthServerLoginError.teachingSessionNotEstablished
            }
            return
        }
        guard url.host == loginURL.host, url.port == loginURL.port, url.path == loginURL.path else {
            throw AuthServerLoginError.loginNotCompleted
        }
        guard data.count < 12_000_000, let html = String(data: data, encoding: .utf8) else {
            throw AuthServerLoginError.invalidResponse
        }
        if try explicitlyRejectsCredentials(html) { throw AuthServerCredentialError.invalidCredentials }
        throw AuthServerLoginError.loginNotCompleted
    }

    /// Detects the teaching system's "no session" landing page. Measured against the live server,
    /// an accepted ticket lands on a 302 toward the teaching home page, while a session-less
    /// response is HTTP 200 whose body navigates back to the authentication host.
    ///
    /// The check deliberately only trusts a navigation target that is the authentication host
    /// over https. A device-side measurement showed a refused login can also yield a 200 body
    /// whose navigation target lies *outside* both known hosts (and no Set-Cookie at all), which
    /// is an interception page rather than the teaching system — such bodies are surfaced via the
    /// `bodyPreview` diagnostic instead of being guessed at here.
    /// - Parameters:
    ///   - html: the response body.
    ///   - url: the final response URL, used to resolve a relative navigation target.
    /// - Returns: true when the body navigates back to the authentication host.
    static func rejectsTicket(html data: Data, relativeTo url: URL) -> Bool {
        guard data.count < 12_000_000, let html = String(data: data, encoding: .utf8) else { return false }
        let pattern = #"location(?:\.href)?\s*=\s*["']([^"']+)["']|location\.replace\(\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let full = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, range: full) {
            let capture = match.range(at: 1).location == NSNotFound ? 2 : 1
            guard capture <= match.numberOfRanges - 1,
                  let range = Range(match.range(at: capture), in: html) else { continue }
            let target = String(html[range])
            guard let resolved = URL(string: target, relativeTo: url)?.absoluteURL,
                  resolved.scheme == "https" else { continue }
            // Only the authentication host counts. A navigation to the teaching host itself is the
            // normal "old UI" hop, not a refused ticket.
            if resolved.host == "auth.wust.edu.cn" { return true }
        }
        return false
    }

    static func explicitlyRejectsCredentials(_ html: String) throws -> Bool {
        let document = try SwiftSoup.parse(html)
        guard try document.getElementById("pwdFromId") != nil else { return false }
        let knownMessages: Set<String> = [
            "用户名或密码错误", "用户名或密码有误", "用户名密码错误",
            "账号或密码错误", "账户或密码错误", "密码错误", "密码不正确",
            "invalid username or password", "invalid credentials"
        ]
        // Inspect designated error regions only; never infer failure from a placeholder/script.
        var messages: [String] = []
        for element in try document.select("#showErrorTip, #msg, .login-error, [role=alert]") {
            if element.hasAttr("hidden") { continue }
            let style = try element.attr("style").filter { !$0.isWhitespace }.lowercased()
            if style.contains("display:none") || style.contains("visibility:hidden") { continue }
            messages.append(try element.text().trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        // An accompanying lock/expiry/verification notice takes precedence over a password hint.
        let otherCauses = ["锁定", "冻结", "禁用", "停用", "已过期", "密码过期", "验证码", "二次认证", "多因素", "locked", "disabled", "expired", "captcha", "two-factor"]
        if messages.contains(where: { text in otherCauses.contains(where: { text.contains($0) }) }) { return false }
        for text in messages {
            let firstSentence = text.components(separatedBy: CharacterSet(charactersIn: "，,。.!！；;\n"))[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if knownMessages.contains(firstSentence) { return true }
        }
        return false
    }
}
