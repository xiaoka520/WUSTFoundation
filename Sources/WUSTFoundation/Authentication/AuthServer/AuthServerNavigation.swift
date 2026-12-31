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

    // A failed navigation probe is inconclusive. Never infer an expired session from it.
    private static func document(_ data: Data) -> Document? {
        guard data.count <= 12_000_000 else {
            ParsingDiagnostics.recordFallback(WUSTFailureReason.tooLarge)
            return nil
        }
        guard let html = String(data: ParsingDiagnostics.withoutByteOrderMarks(data), encoding: .utf8) else {
            ParsingDiagnostics.recordFallback(WUSTFailureReason.format)
            return nil
        }
        do { return try SwiftSoup.parse(html) }
        catch {
            ParsingDiagnostics.recordFallback(WUSTFailureReason.format)
            return nil
        }
    }

    /// Only call for an HTTP 200 response on the official authentication origin.
    static func loginPage(in data: Data) throws -> LoginPage {
        guard let page = document(data) else { return .unknown }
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
            // Expired teaching sessions also navigate to the legacy CAS login endpoint.
            host == "auth.wust.edu.cn" && (path == "/authserver/login" || path == "/lyuapServer/login")
        }
        var requiresGatewayVerification: Bool {
            host == "atrust.wust.edu.cn" && path == "/controller/v1/public/verify"
        }
        var requiresUserVerification: Bool {
            requiresGatewayVerification || (host == AuthServerReAuthService.host && path == AuthServerReAuthService.viewPath)
        }
    }

    static func targets(in data: Data, relativeTo base: URL?) -> [Target] {
        guard let page = document(data) else { return [] }
        let scripts: Elements
        do { scripts = try page.select("script") }
        catch {
            ParsingDiagnostics.recordFallback(WUSTFailureReason.format)
            return []
        }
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
        _ = try checkedTargets(data: data, url: url)
    }

    private static func checkedTargets(data: Data, url: URL?) throws -> [Target] {
        if let url, target(for: url)?.requiresGatewayVerification == true {
            throw AuthServerLoginError.gatewayVerificationRequired
        }
        let destinations = targets(in: data, relativeTo: url)
        guard !destinations.contains(where: \.requiresGatewayVerification) else {
            throw AuthServerLoginError.gatewayVerificationRequired
        }
        return destinations
    }

    static func checkServiceLanding(data: Data, url: URL) throws {
        if try checkedTargets(data: data, url: url).contains(where: { $0.host == "auth.wust.edu.cn" }) {
            throw AuthServerLoginError.teachingSessionNotEstablished
        }
    }

    /// Only confirmed navigation to the CAS login can trigger teaching session renewal.
    /// A separate verification page wins if the response contains both kinds of scripts.
    static func teachingAuthenticationTarget(data: Data, url: URL?) -> Target? {
        guard let url, url.host == "bkjx.wust.edu.cn" else { return nil }
        let destinations = targets(in: data, relativeTo: url)
        return destinations.first(where: \.requiresUserVerification) ?? destinations.first(where: \.requiresLogin)
    }
}
