import Foundation
import Security

public enum PasskeyRegistrationVerificationMethod: String, Sendable, Codable, CaseIterable {
    case phone, email, otp, password
}

/// Personal-center verification, distinct from the auth-server login challenge.
public struct PasskeyRegistrationChallenge: Sendable, CustomStringConvertible {
    public let id: UUID
    public let methods: [PasskeyRegistrationVerificationMethod]
    public let unsupportedMethods: [String]
    public let maskedPhone: String?
    public let maskedEmail: String?
    /// A stored token was attempted once and rejected. Never silently retry the same token.
    public let automaticOTPRejected: Bool
    public var description: String { "PasskeyRegistrationChallenge(methods: \(methods.map(\.rawValue)))" }
}

public struct PasskeyRegistrationCodeReceipt: Sendable {
    public let resendAfterSeconds: Int?
}

public struct PasskeyRegistrationResult: Sendable, CustomStringConvertible {
    public let binding: AuthServerPasskeyBinding
    public let credentialID: Data
    /// The label shown on the school's device list, e.g. "FiveEggs K7M2QX". Not sensitive.
    public let label: String
    public var description: String { "PasskeyRegistrationResult(<redacted>)" }
}

public enum PasskeyRegistrationOutcome: Sendable {
    case registered(PasskeyRegistrationResult)
    case verificationRequired(PasskeyRegistrationChallenge)
}

public enum PasskeyRegistrationError: Error, Sendable, Equatable, LocalizedError {
    case browserIdentityUnavailable
    case invalidOperation
    case deviceNotFound
    case invalidApplicationName
    case invalidDeviceName, invalidResponse, authenticationRequired, operationInProgress
    case verificationNotPending, staleChallenge, unsupportedMethod, invalidInput
    case rejected(code: String)
    case requestRejected(endpoint: String, code: String, reason: String? = nil)
    /// The school may have accepted the new credential. Retain its key and do not register
    /// again automatically; no binding is reported until the school actually returns one.
    case completionUncertain

    case responseTooLarge, unexpectedRedirect, unexpectedStatusCode(Int)
    case invalidChallenge, invalidRelyingParty, devicePageLimitExceeded

    public var errorDescription: String? {
        switch self {
        case .browserIdentityUnavailable: "学校浏览器身份初始化未完成，已停止密钥操作。"
        case .invalidOperation: "移除流程不能登记新密钥。"
        case .deviceNotFound: "学校设备列表中未找到当前密钥，请检查学校登记记录。"
        case .invalidApplicationName: "App 名称须为 1–128 字节的可打印 ASCII 文本。"
        case .invalidDeviceName: "设备名称不能为空或超过 64 个字符。"
        case .responseTooLarge: "设备密钥响应超过大小限制。"
        case .unexpectedRedirect: "设备密钥请求跳转到了非预期地址。"
        case .unexpectedStatusCode(let status): "设备密钥请求失败（HTTP \(status)）。"
        case .invalidChallenge: "设备密钥登记挑战缺失或格式无效。"
        case .invalidRelyingParty: "设备密钥登记请求的域名无效或与学校不匹配。"
        case .devicePageLimitExceeded: "已达到设备列表查询页数上限，无法确认目标密钥是否存在。"
        case .invalidResponse: "学校设备密钥接口响应不符合预期。"
        case .authenticationRequired: "学校个人中心会话已失效，请重新登录。"
        case .operationInProgress: "设备密钥请求正在进行中。"
        case .verificationNotPending: "当前没有待完成的设备登记身份验证。"
        case .staleChallenge: "设备登记验证已被替换，请使用最新的验证提示。"
        case .unsupportedMethod: "学校未提供此验证方式，请选择其他方式。"
        case .invalidInput: "请填写有效的验证码或密码。"
        case .requestRejected(let endpoint, let code, let reason):
            "学校请求失败（\(endpoint)，业务码 \(code)）。" + (reason.map { " " + $0 } ?? "")
        case .rejected(let code): "学校未接受设备密钥请求（业务码 \(code)）。"
        case .completionUncertain: "登记请求已发出，但未收到确定结果。已保留本机密钥，请检查学校设备记录后再操作。"
        }
    }
}

/// Source label only, never proof of credential ownership. One random six-character code
/// per operation flow: "FiveEggs K7M2QX"; "WF K7M2QX" when the caller names no application.
public struct PasskeyApplicationIdentity: Sendable {
    /// Unambiguous upper-case alphabet: no O/0, I/1, so a user can read the code on the
    /// school's device list without mistaking characters.
    static let codeAlphabet: [Character] = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let codeLength = 6
    /// Label used when `applicationName` is empty or nil.
    public static let defaultApplicationName = "WF"

    public let sourceIdentifier: String
    public let userAgent: String
    public init(applicationName: String? = nil) throws {
        let trimmed = (applicationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? Self.defaultApplicationName : trimmed
        guard name.utf8.count <= 128,
              name.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value <= 126 }),
              !name.contains(where: { $0.isWhitespace }) else {
            throw PasskeyRegistrationError.invalidApplicationName
        }
        sourceIdentifier = name + " " + Self.randomCode()
        // The personal-center device management API rejects mobile user agents with
        // "当前设备不支持此功能" (code -1), while the same session works with a desktop UA.
        // Use a desktop-compatible prefix on every platform; the app name/code suffix
        // still identifies the originating client.
        userAgent = AuthServerRequestHeaders.userAgent + " " + sourceIdentifier
    }

    /// Cryptographically random code from `codeAlphabet`.
    static func randomCode() -> String {
        var bytes = [UInt8](repeating: 0, count: codeLength)
        for index in bytes.indices {
            // Rejection sampling keeps the distribution uniform.
            while true {
                var byte: UInt8 = 0
                if SecRandomCopyBytes(kSecRandomDefault, 1, &byte) != errSecSuccess {
                    byte = UInt8.random(in: 0...255)
                }
                let limit = 256 - (256 % codeAlphabet.count)
                if Int(byte) < limit {
                    bytes[index] = UInt8(Int(byte) % codeAlphabet.count)
                    break
                }
            }
        }
        return String(bytes.map { codeAlphabet[Int($0)] })
    }
}

public enum PasskeyRemovalOutcome: Sendable {
    case removed
    case verificationRequired(PasskeyRegistrationChallenge)
}
