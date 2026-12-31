import Foundation
import SwiftSoup

/// Explicit rejections shown by the school's login form.
public enum AuthServerCredentialError: Error, Sendable, Equatable, LocalizedError {
    /// 账号或密码错误，请检查后重试。
    case invalidCredentials

    /// The school explicitly reports a frozen or locked account. Stop automatic sign-in.
    case accountFrozen

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidCredentials: "账号或密码错误，请检查后重试。"
        case .accountFrozen: "学校账号已被冻结或锁定，请按学校统一认证页面的提示处理。"
        }
    }
}

enum AuthServerPasswordResponse {
    static func verifiedSchoolSessionDuringTeachingOutage(
        data: Data, response: URLResponse, service: URL, using session: URLSession
    ) async throws -> Bool {
        guard let http = response as? HTTPURLResponse, (500..<600).contains(http.statusCode),
              service.host == "bkjx.wust.edu.cn", let url = http.url,
              url.scheme == "https", url.host == service.host, (url.port ?? 443) == 443,
              url.path == "/jsxsd" || url.path.hasPrefix("/jsxsd/") else { return false }
        try AuthServerNavigation.checkGateway(data: data, url: url)
        do { _ = try await PersonalCenterService().fetchNicknameCore(using: session) }
        catch PersonalCenterError.authenticationRequired { return false }
        return true
    }

    /// Void form for the public service: a secondary-verification challenge is surfaced as
    /// `AuthServerLoginError.reAuthRequired` rather than silently reported as success.
    static func validate(data: Data, response: URLResponse, loginURL: URL, service: URL) throws {
        if case .reAuthRequired(let challenge) = try resolve(data: data, response: response, loginURL: loginURL, service: service) {
            throw AuthServerLoginError.reAuthRequired(challenge)
        }
    }

    /// Classifies the final password response. A navigation to the official reAuth view is a
    /// secondary-verification challenge, not a credential failure and not a generic
    /// `loginNotCompleted`; the caller keeps the same session to finish it.
    static func resolve(data: Data, response: URLResponse, loginURL: URL, service: URL) throws -> AuthServerPasswordOutcome {
        let response = try AuthServerLoginService.http(response)
        guard let url = response.url, url.scheme == "https" else { throw WUSTOperation.login.issue(.redirect, "loginURL") }
        try AuthServerNavigation.checkGateway(data: data, url: url)
        if AuthServerReAuthService.isView(url) {
            let challenge = try AuthServerReAuthService.challenge(from: data, url: url)
            // The page cannot redirect the caller's target: the original service wins.
            guard challenge.service == service else { throw AuthServerLoginError.invalidForm }
            return .reAuthRequired(challenge)
        }
        if AuthServerNavigation.reachedService(service, at: url) {
            try AuthServerNavigation.checkServiceLanding(data: data, url: url)
            return .completed
        }
        guard url.host == loginURL.host, url.port == loginURL.port, url.path == loginURL.path else {
            throw AuthServerLoginError.loginNotCompleted
        }
        guard data.count < 12_000_000 else { throw WUSTOperation.login.issue(.tooLarge, "loginPage") }
        guard let html = String(data: data, encoding: .utf8) else {
            throw WUSTOperation.login.issue(.format, "loginPage")
        }
        if let rejection = try credentialError(html) { throw rejection }
        throw AuthServerLoginError.loginNotCompleted
    }

    static func credentialError(_ html: String) throws -> AuthServerCredentialError? {
        try credentialError(in: SwiftSoup.parse(html))
    }

    static func credentialError(in document: Document) throws -> AuthServerCredentialError? {
        guard try document.getElementById("pwdFromId") != nil else { return nil }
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
        // Match a reported account state, never a warning about a future lockout.
        for message in messages {
            let compact = message.filter { !$0.isWhitespace }
            let state = #"(?:[账帐][号户]|用户)(?:已(?:经)?被?|处于)(?:暂时|临时)?(?:冻结|锁定)"#
            let direct = #"(?:^|[，,。！!：:])(?:您的?|该|当前)?(?:[账帐][号户]|用户)被(?:暂时|临时)?(?:冻结|锁定)"#
            if compact.range(of: state, options: .regularExpression) != nil ||
                compact.range(of: direct, options: .regularExpression) != nil ||
                message.range(of: #"\baccount (?:is |has been )(?:temporarily )?(?:locked|frozen)\b"#, options: .regularExpression) != nil {
                return .accountFrozen
            }
        }
        // An accompanying lock/expiry/verification notice takes precedence over a password hint.
        let otherCauses = ["锁定", "冻结", "禁用", "停用", "已过期", "密码过期", "验证码", "二次认证", "多因素", "locked", "frozen", "disabled", "expired", "captcha", "two-factor"]
        if messages.contains(where: { text in otherCauses.contains(where: { text.contains($0) }) }) { return nil }
        for text in messages {
            let firstSentence = text.components(separatedBy: CharacterSet(charactersIn: "，,。.!！；;\n"))[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if knownMessages.contains(firstSentence) { return .invalidCredentials }
        }
        return nil
    }
}
