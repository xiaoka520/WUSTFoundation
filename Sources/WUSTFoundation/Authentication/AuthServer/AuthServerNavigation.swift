import Foundation
import SwiftSoup

// Recognizes a small static subset; never executes JavaScript or follows captured tickets.
enum AuthServerNavigation {
    // CAS compares service identifiers literally. The transport still requires HTTPS.
    static func serviceIdentifier(for service: URL) -> String {
        service == NoticeURL.campusCallback ? NoticeURL.campusServiceID : service.absoluteString
    }

    /// The personal center and CAS share a host. A login or re-auth page on
    /// that host is not a successful landing for the requested service.
    static func reachedService(_ service: URL, at url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              (url.port ?? 443) == (service.port ?? 443) else { return false }
        // A recognized terminal URL only completes CAS navigation. The inbox
        // response must independently confirm the Chaoxing business session.
        if service == ChaoxingInbox.entry { return ChaoxingInbox.isSSOLanding(url) }
        guard url.host == service.host else { return false }
        return service.host != "auth.wust.edu.cn" || url.path == service.path
    }

    enum LoginPage { case form, unregistered, unknown }

    /// Only call for an HTTP 200 response on the official authentication origin.
    static func loginPage(in data: Data) throws -> LoginPage {
        guard data.count <= 12_000_000, let html = String(data: data, encoding: .utf8),
              let page = try? SwiftSoup.parse(html) else { return .unknown }
        if try AuthServerPasswordResponse.credentialError(in: page) == .accountFrozen {
            throw AuthServerCredentialError.accountFrozen
        }
        if try page.text().contains("应用未注册") || page.title().contains("应用未注册") {
            return .unregistered
        }
        if try !page.select("form#pwdFromId, form#phoneFromId, form#loginFromId, form#qrLoginForm").isEmpty() {
            return .form
        }
        return .unknown
    }

    struct Target {
        let host: String
        let path: String
        var requiresLogin: Bool {
            host == "auth.wust.edu.cn" && path == "/authserver/login"
        }
        var requiresGatewayVerification: Bool {
            host == "atrust.wust.edu.cn" && path == "/controller/v1/public/verify"
        }
    }

    static func targets(in data: Data, relativeTo base: URL?) -> [Target] {
        guard data.count <= 12_000_000, let html = String(data: data, encoding: .utf8),
              let document = try? SwiftSoup.parse(html), let scripts = try? document.select("script") else { return [] }
        var result: [Target] = []
        for element in scripts {
            let source = element.data()
            // Preserve strings while removing comments, so commented-out navigation is ignored.
            let tokens = matches(#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|/\*[\s\S]*?\*/|//[^\r\n]*"#, in: source)
            var script = source
            for token in tokens.reversed() {
                guard let range = Range(token.range, in: source) else { continue }
                if source[range].hasPrefix("//") || source[range].hasPrefix("/*") {
                    script.replaceSubrange(range, with: " ")
                }
            }
            let quoted = matches(#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#, in: script).map(\.range)
            func insideString(_ position: Int) -> Bool {
                quoted.contains { NSLocationInRange(position, $0) }
            }
            let navigation = #"(?:^|[;{}\r\n])\s*(?:(?:window|document)\.)?location(?:\.href)?\s*=\s*([^;\r\n}]+)\s*(?=[;\r\n}]|$)|(?:^|[;{}\r\n])\s*(?:(?:window|document)\.)?location\.(?:replace|assign)\(\s*([^\r\n]+?)\s*\)\s*(?=[;\r\n}]|$)"#
            for match in matches(navigation, in: script) {
                guard !insideString(match.range.location) else { continue }
                let index = match.range(at: 1).location == NSNotFound ? 2 : 1
                guard let range = Range(match.range(at: index), in: script) else { continue }
                let expression = String(script[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                var literal = stringLiteral(expression)
                if literal == nil, expression.range(of: #"\A[A-Za-z_$][A-Za-z0-9_$]*\z"#, options: .regularExpression) != nil {
                    let name = NSRegularExpression.escapedPattern(for: expression)
                    let assignments = matches("(?<![A-Za-z0-9_$.])" + name + #"\s*(?:=(?!=)|\+=|\+\+|-=|--)"#, in: script)
                    let declarations = matches(#"\b(?:var|let|const)\s+"# + name + #"\s*=\s*([^;\r\n]+)\s*(?=[;\r\n]|$)"#, in: script)
                    if assignments.count == 1, declarations.count == 1,
                       let declaration = declarations.first, !insideString(declaration.range.location),
                       NSMaxRange(declaration.range) <= match.range.location,
                       let valueRange = Range(declaration.range(at: 1), in: script) {
                        literal = stringLiteral(String(script[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                guard let literal, let url = URL(string: literal, relativeTo: base)?.absoluteURL,
                      let target = target(for: url) else { continue }
                result.append(target)
            }
        }
        return result
    }

    static func target(for url: URL) -> Target? {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host, ["auth.wust.edu.cn", "bkjx.wust.edu.cn", "atrust.wust.edu.cn"].contains(host),
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return nil }
        return Target(host: host, path: path)
    }

    private static func stringLiteral(_ expression: String) -> String? {
        guard let first = expression.first, first == "\"" || first == "'", expression.last == first else { return nil }
        let value = String(expression.dropFirst().dropLast())
        guard !value.contains(first), !value.contains("\\"), !value.contains("\n"), !value.contains("\r") else { return nil }
        return value
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    static func checkGateway(data: Data, url: URL?) throws {
        if (url?.scheme == "https" && url?.host == "atrust.wust.edu.cn" && url?.path == "/controller/v1/public/verify" &&
            url?.user == nil && url?.password == nil && (url?.port == nil || url?.port == 443)) ||
            targets(in: data, relativeTo: url).contains(where: \.requiresGatewayVerification) {
            throw AuthServerLoginError.gatewayVerificationRequired
        }
    }

    static func checkServiceLanding(data: Data, url: URL) throws {
        try checkGateway(data: data, url: url)
        if targets(in: data, relativeTo: url).contains(where: { $0.host == "auth.wust.edu.cn" }) {
            throw AuthServerLoginError.teachingSessionNotEstablished
        }
    }

    /// An expired teaching session is often answered with HTTP 200 and a page whose script navigates
    /// back to the auth server or gateway, instead of an HTTP redirect. Callers that serve
    /// `bkjx.wust.edu.cn` pages should treat such a body as an authentication failure, not as
    /// unparseable content.
    static func redirectsToAuthentication(data: Data, url: URL?) -> Bool {
        guard let url, url.host == "bkjx.wust.edu.cn" else { return false }
        return targets(in: data, relativeTo: url).contains { $0.host != "bkjx.wust.edu.cn" }
    }
}
