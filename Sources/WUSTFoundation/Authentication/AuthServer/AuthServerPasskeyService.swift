import CoreFoundation
import CryptoKit
import Foundation
import SwiftSoup

/// Public identifiers from the school's existing browser binding, not a private key.
/// The school calls these `anonbiometricsu` and `anonbiometricsd` in its own local storage.
public struct AuthServerPasskeyBinding: Sendable, CustomStringConvertible {
    /// 所属平台的用户标识。
    public let userID: String
    /// 平台中的设备标识。
    public let deviceID: String
    /// 关联学校用户标识与已注册设备标识，二者应来自同一账号。
    public init(userID: String, deviceID: String) {
        self.userID = userID
        self.deviceID = deviceID
    }
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "AuthServerPasskeyBinding(<redacted>)" }
}

/// A fresh, single-use request. The caller must use a real WebAuthn authenticator.
/// This API does not grant an app access to Safari's credentials or waive associated domains.
public struct AuthServerPasskeyRequest: Sendable, CustomStringConvertible {
    /// 当前验证挑战，仅供本次流程使用。
    public let challenge: Data
    /// 通行密钥依赖方的域标识。
    public let relyingPartyID: String
    /// 当前挑战允许的凭证标识集合。
    public let allowedCredentialIDs: [Data]
    /// 等待上限，单位为毫秒。
    public let timeoutMilliseconds: Int?
    /// 服务端要求的本地用户验证方式。
    public let userVerificationPreference: String?
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "AuthServerPasskeyRequest(<redacted>)" }
}

/// An assertion returned by the authenticator, never a private key.
public struct AuthServerPasskeyAssertion: Sendable, CustomStringConvertible {
    /// 认证凭证的标识，禁止写入日志。
    public let credentialID: Data
    /// 认证器返回的断言数据，请勿记录。
    public let authenticatorData: Data
    /// 客户端生成的认证数据，禁止写入日志。
    public let clientDataJSON: Data
    /// 认证器生成的签名，禁止写入日志。
    public let signature: Data
    /// 认证器返回的用户句柄，禁止写入日志。
    public let userHandle: Data?

    /// 封装当前挑战产生的凭证、认证器数据、客户端数据和签名。
    public init(credentialID: Data, authenticatorData: Data, clientDataJSON: Data,
                signature: Data, userHandle: Data? = nil) {
        self.credentialID = credentialID
        self.authenticatorData = authenticatorData
        self.clientDataJSON = clientDataJSON
        self.signature = signature
        self.userHandle = userHandle
    }
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "AuthServerPasskeyAssertion(<redacted>)" }
}

/// 通行密钥绑定、挑战和服务端应答错误。
public enum AuthServerPasskeyError: Error, Sendable, Equatable, LocalizedError {
    /// 请提供学校已登记的通行密钥绑定标识。
    case invalidBinding
    /// 学校未提供此通行密钥的登录挑战，请使用学校页面检查绑定。
    case unavailable
    /// 通行密钥签名与本次学校登录挑战不匹配。
    case invalidAssertion
    /// 通行密钥响应超过大小限制。
    case responseTooLarge
    /// 通行密钥请求跳转到了非预期地址。
    case unexpectedRedirect
    /// 通行密钥登录挑战缺失或格式无效。
    case invalidChallenge
    /// 通行密钥登录请求的域名无效或与学校不匹配。
    case invalidRelyingParty
    /// 学校返回的可用通行密钥列表无效。
    case invalidCredentialList

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidBinding: "请提供学校已登记的通行密钥绑定标识。"
        case .unavailable: "学校未提供此通行密钥的登录挑战，请使用学校页面检查绑定。"
        case .responseTooLarge: "通行密钥响应超过大小限制。"
        case .unexpectedRedirect: "通行密钥请求跳转到了非预期地址。"
        case .invalidChallenge: "通行密钥登录挑战缺失或格式无效。"
        case .invalidRelyingParty: "通行密钥登录请求的域名无效或与学校不匹配。"
        case .invalidCredentialList: "学校返回的可用通行密钥列表无效。"
        case .invalidAssertion: "通行密钥签名与本次学校登录挑战不匹配。"
        }
    }
}

/// Implements the school's public `fido.js` startAssertion → fidoLogin form protocol.
/// Registration is deliberately left to the official site; no credential is created or replaced.
struct AuthServerPasskeyService {
    static let host = "auth.wust.edu.cn"
    static var userAgent: String {
        do { return try PasskeyApplicationIdentity().userAgent }
        catch {
            ParsingDiagnostics.recordFallback(error)
            return AuthServerRequestHeaders.userAgent
        }
    }

    static func validateBinding(_ binding: AuthServerPasskeyBinding) throws {
        guard !binding.userID.isEmpty, !binding.deviceID.isEmpty,
              binding.userID.utf8.count <= 1024, binding.deviceID.utf8.count <= 4096 else {
            throw AuthServerPasskeyError.invalidBinding
        }
    }

    func login(binding: AuthServerPasskeyBinding, using session: URLSession, userAgent: String = Self.userAgent,
               service: URL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!,
               sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
               authenticate: @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion)
        async throws -> AuthServerPasswordOutcome {
        try Self.validateBinding(binding)
        let preparation = try await AuthServerLoginService().prepare(service: service, using: session, prepareAutomaticCaptcha: false, sessionDiagnostics: sessionDiagnostics, diagnostics: nil)
        guard let html = preparation.html else { return .completed }
        let submission = try await makeSubmission(binding: binding, using: session, userAgent: userAgent,
            html: html, loginURL: preparation.loginURL, authenticate: authenticate)
        let (data, completed) = try await AuthServerLoginService.load(submission, using: session,
            delegate: AuthServerRedirectPolicy(authenticationHost: Self.host, service: preparation.service, diagnostics: sessionDiagnostics))
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: completed, body: data, diagnostics: sessionDiagnostics)
        if try await AuthServerPasswordResponse.verifiedSchoolSessionDuringTeachingOutage(
            data: data, response: completed, service: preparation.service, using: session
        ) { return .completed }
        return try AuthServerPasswordResponse.resolve(data: data, response: completed,
            loginURL: preparation.loginURL, service: preparation.service)
    }

    private func makeSubmission(binding: AuthServerPasskeyBinding, using session: URLSession, userAgent: String,
                        html: String, loginURL: URL,
                        authenticate: @Sendable (AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion) async throws -> URLRequest {
        let fields = try Self.formFields(html: html, loginURL: loginURL)
        let endpoint = URL(string: "https://auth.wust.edu.cn/authserver/startAssertion")!
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: true, referer: loginURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json;charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["userId": binding.userID, "id": binding.deviceID])
        let bytes: Data
        do {
            (bytes, _) = try await HTTPTransport().bounded(
                request, limit: 999_999, using: session,
                delegate: AuthServerRedirectPolicy(authenticationHost: Self.host)
            ) { response in
                let http = try AuthServerLoginService.http(response)
                guard http.url == endpoint else { throw AuthServerPasskeyError.unexpectedRedirect }
            }
        } catch HTTPError.responseTooLarge {
            throw AuthServerPasskeyError.responseTooLarge
        }
        let context = try Self.parseRequest(bytes)
        try Task.checkCancellation()
        let assertion = try await authenticate(context.options)
        try Task.checkCancellation()
        return try Self.submission(assertion, context: context, fields: fields,
                                              binding: binding, loginURL: loginURL, userAgent: userAgent)
    }

    struct Context {
        let options: AuthServerPasskeyRequest
        let requestID: String
        let sessionToken: String?
    }

    static func challenge(_ value: Any?, operation: WUSTOperation, path: StaticString) throws -> Data {
        guard let encoded = value as? String, let bytes = decode(encoded),
              (16...1024).contains(bytes.count) else {
            throw operation.badField(value, path, expected: String.self)
        }
        return bytes
    }

    static func parseRequest(_ data: Data) throws -> Context {
        let op = WUSTOperation.login
        let root = try op.object(data)
        let request = try op.required(root, "result.request", as: [String: Any].self)
        guard let id = request["requestId"] as? String, !id.isEmpty, id.utf8.count < 4096 else {
            throw op.badField(request["requestId"], "result.request.requestId", expected: String.self)
        }
        let options = try op.required(root, "result.request.publicKeyCredentialRequestOptions", as: [String: Any].self)
        let challenge = try Self.challenge(options["challenge"], operation: op,
                                           path: "result.request.publicKeyCredentialRequestOptions.challenge")
        let rp: String
        if let value = options["rpId"] {
            guard let string = value as? String, [host, "wust.edu.cn"].contains(string) else {
                throw op.badField(value, "result.request.publicKeyCredentialRequestOptions.rpId", expected: String.self)
            }
            rp = string
        } else { rp = host }
        var allowed: [Data] = []
        if let value = options["allowCredentials"] {
            guard let entries = value as? [Any], entries.count <= 100 else {
                throw op.badField(value, "result.request.publicKeyCredentialRequestOptions.allowCredentials", expected: [Any].self)
            }
            for item in entries {
                guard let entry = item as? [String: Any] else {
                    throw op.badField(item, "allowCredentials.item", expected: [String: Any].self)
                }
                guard entry["type"] as? String == "public-key" else {
                    throw op.badField(entry["type"], "allowCredentials.item.type", expected: String.self)
                }
                guard let encoded = entry["id"] as? String, let id = decode(encoded), !id.isEmpty, id.count <= 4096 else {
                    throw op.badField(entry["id"], "allowCredentials.item.id", expected: String.self)
                }
                allowed.append(id)
            }
        }
        let timeout: Int?
        if let value = options["timeout"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw op.issue(value is NSNull ? .null : .type, "result.request.publicKeyCredentialRequestOptions.timeout")
            }
            guard let milliseconds = JSONScalar.integer(number), (1...300_000).contains(milliseconds) else {
                throw op.issue(.format, "result.request.publicKeyCredentialRequestOptions.timeout")
            }
            timeout = milliseconds
        } else { timeout = nil }
        let token: String?
        if let value = request["sessionToken"], !(value is NSNull) {
            guard let string = value as? String, !string.isEmpty, string.utf8.count < 16_384 else {
                throw op.badField(value, "result.request.sessionToken", expected: String.self)
            }
            token = string
        } else { token = nil }
        let preference: String?
        if let value = options["userVerification"] {
            guard let string = value as? String, !string.isEmpty else {
                throw op.badField(value, "result.request.publicKeyCredentialRequestOptions.userVerification", expected: String.self)
            }
            preference = string
        } else { preference = nil }
        return Context(options: AuthServerPasskeyRequest(challenge: challenge, relyingPartyID: rp,
            allowedCredentialIDs: allowed, timeoutMilliseconds: timeout,
            userVerificationPreference: preference), requestID: id, sessionToken: token)
    }

    static func formFields(html: String, loginURL: URL) throws -> [String: String] {
        let document = try SwiftSoup.parse(html)
        guard let form = try document.select("#fidoLoginDiv form").first(),
              try form.attr("method").lowercased() == "post",
              let action = URL(string: try form.attr("action"), relativeTo: loginURL)?.absoluteURL,
              action.scheme == "https", action.host == host, action.port == nil || action.port == 443,
              action.path == "/authserver/login" else { throw AuthServerPasskeyError.unavailable }
        var fields: [String: String] = [:]
        for input in try form.select("input[type=hidden][name]") {
            let name = try input.attr("name")
            guard fields[name] == nil else { throw WUSTOperation.login.issue(.inconsistent, "form") }
            fields[name] = try input.attr("value")
        }
        guard fields["cllt"] == "fidoLogin", fields["_eventId"] == "submit",
              let execution = fields["execution"], !execution.isEmpty else { throw AuthServerPasskeyError.unavailable }
        return fields.filter { ["_eventId", "cllt", "dllt", "lt", "execution"].contains($0.key) }
    }

    static func submission(_ assertion: AuthServerPasskeyAssertion, context: Context, fields: [String: String],
                           binding: AuthServerPasskeyBinding, loginURL: URL, userAgent: String = Self.userAgent) throws -> URLRequest {
        try validate(assertion, for: context.options)
        var response: [String: Any] = ["authenticatorData": encode(assertion.authenticatorData),
            "clientDataJSON": encode(assertion.clientDataJSON), "signature": encode(assertion.signature),
            "userHandle": assertion.userHandle.map(encode) as Any? ?? NSNull()]
        // Extension results are intentionally empty; they cannot replace signature verification.
        response = ["type": "public-key", "id": encode(assertion.credentialID), "response": response,
                    "clientExtensionResults": [String: String]()]
        let body: [String: Any] = ["requestId": context.requestID, "credential": response,
                                   "sessionToken": context.sessionToken as Any? ?? NSNull()]
        var fields = fields
        fields["username"] = binding.userID
        fields["responseJson"] = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        var form = URLComponents()
        form.queryItems = fields.keys.sorted().map { URLQueryItem(name: $0, value: fields[$0]) }
        guard let encoded = form.percentEncodedQuery else { throw WUSTOperation.login.issue(.format, "form") }
        var request = URLRequest(url: loginURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: false, referer: loginURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(encoded.replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }

    static func validate(_ assertion: AuthServerPasskeyAssertion, for request: AuthServerPasskeyRequest) throws {
        guard !assertion.credentialID.isEmpty, assertion.credentialID.count <= 4096,
              request.allowedCredentialIDs.isEmpty || request.allowedCredentialIDs.contains(assertion.credentialID),
              (37...16_384).contains(assertion.authenticatorData.count),
              (1...16_384).contains(assertion.signature.count), assertion.clientDataJSON.count < 65_536,
              (assertion.userHandle?.count ?? 0) <= 4096,
              let client = try? JSONSerialization.jsonObject(with: assertion.clientDataJSON) as? [String: Any],
              client["type"] as? String == "webauthn.get",
              client["origin"] as? String == "https://auth.wust.edu.cn",
              let challenge = client["challenge"] as? String, decode(challenge) == request.challenge,
              client["crossOrigin"] == nil || (client["crossOrigin"] as? Bool) == false,
              Data(assertion.authenticatorData.prefix(32)) == Data(SHA256.hash(data: Data(request.relyingPartyID.utf8))),
              let flags = assertion.authenticatorData.dropFirst(32).first, flags & 0x05 == 0x05 else { throw AuthServerPasskeyError.invalidAssertion }
        // The server verifies the cryptographic signature, credential ownership and replay status.
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ text: String) -> Data? {
        guard text.utf8.count <= 90_000, !text.isEmpty,
              text.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              text.count % 4 != 1 else { return nil }
        let value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: value + String(repeating: "=", count: (4 - value.count % 4) % 4)),
              encode(data) == text else { return nil }
        return data
    }
}
