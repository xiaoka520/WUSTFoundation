import Foundation
import Security

/// 管理通行密钥前学校提供的身份核验方式。
public enum PasskeyRegistrationVerificationMethod: String, Sendable, Codable, CaseIterable {
    /// 手机验证。
    case phone
    /// 邮箱验证码。
    case email
    /// 动态口令。
    case otp
    /// 使用密码验证。
    case password
}

/// Personal-center verification, distinct from the auth-server login challenge.
public struct PasskeyRegistrationChallenge: Sendable, CustomStringConvertible {
    /// 当前资源在所属业务范围内的标识。
    public let id: UUID
    /// 当前流程可供选择的验证方式。
    public let methods: [PasskeyRegistrationVerificationMethod]
    /// 当前客户端无法处理的验证方式。
    public let unsupportedMethods: [String]
    /// 经遮蔽的手机号提示。
    public let maskedPhone: String?
    /// 经遮蔽的邮箱提示。
    public let maskedEmail: String?
    /// A stored token was attempted once and rejected. Never silently retry the same token.
    public let automaticOTPRejected: Bool
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "PasskeyRegistrationChallenge(methods: \(methods.map(\.rawValue)))" }
}

/// 验证码发送回执，包含可再次发送前的等待时间。
public struct PasskeyRegistrationCodeReceipt: Sendable {
    /// 允许重新发送验证码前需等待的秒数。
    public let resendAfterSeconds: Int?
}

/// 注册完成后的设备绑定、凭证标识和展示名称。
public struct PasskeyRegistrationResult: Sendable, CustomStringConvertible {
    /// 当前操作关联的绑定信息，禁止写入日志。
    public let binding: AuthServerPasskeyBinding
    /// 认证凭证的标识，禁止写入日志。
    public let credentialID: Data
    /// The label shown on the school's device list, e.g. "FiveEggs K7M2QX". Not sensitive.
    public let label: String
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "PasskeyRegistrationResult(<redacted>)" }
}

/// 通行密钥注册结果。需要验证码时应继续当前注册流程。
public enum PasskeyRegistrationOutcome: Sendable {
    /// 登记成功，关联值为登记结果。
    case registered(PasskeyRegistrationResult)
    /// 需继续完成验证，关联值给出本次挑战允许的方式和账号提示。
    case verificationRequired(PasskeyRegistrationChallenge)
}

/// 注册或管理通行密钥时的身份验证、设备和凭证错误。
public enum PasskeyRegistrationError: Error, Sendable, Equatable, LocalizedError {
    /// 学校浏览器身份初始化未完成，已停止密钥操作。
    case browserIdentityUnavailable
    /// 移除流程不能登记新密钥。
    case invalidOperation
    /// 学校设备列表中未找到当前密钥，请检查学校登记记录。
    case deviceNotFound
    /// App 名称须为 1–128 字节的可打印 ASCII 文本。
    case invalidApplicationName
    /// 设备名称不能为空或超过 64 个字符。
    case invalidDeviceName
    /// 学校个人中心会话已失效，请重新登录。
    case authenticationRequired
    /// 设备密钥请求正在进行中。
    case operationInProgress
    /// 当前没有待完成的设备登记身份验证。
    case verificationNotPending
    /// 设备登记验证已被替换，请使用最新的验证提示。
    case staleChallenge
    /// 学校未提供此验证方式，请选择其他方式。
    case unsupportedMethod
    /// 请填写有效的验证码或密码。
    case invalidInput
    /// 学校未接受设备密钥请求。
    case rejected(code: String)
    /// 关联被拒绝的接口、业务码和可选原因，请勿记录原始响应。
    case requestRejected(endpoint: String, code: String, reason: String? = nil)
    /// The school may have accepted the new credential. Retain its key and do not register
    /// again automatically; no binding is reported until the school actually returns one.
    case completionUncertain

    /// 设备密钥响应超过大小限制。
    case responseTooLarge
    /// 设备密钥请求跳转到了非预期地址。
    case unexpectedRedirect
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 设备密钥登记挑战缺失或格式无效。
    case invalidChallenge
    /// 设备密钥登记请求的域名无效或与学校不匹配。
    case invalidRelyingParty
    /// 已达到设备列表查询页数上限，无法确认目标密钥是否存在。
    case devicePageLimitExceeded

    /// 供调用方展示的本地化错误说明。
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
        case .authenticationRequired: "学校个人中心会话已失效，请重新登录。"
        case .operationInProgress: "设备密钥请求正在进行中。"
        case .verificationNotPending: "当前没有待完成的设备登记身份验证。"
        case .staleChallenge: "设备登记验证已被替换，请使用最新的验证提示。"
        case .unsupportedMethod: "学校未提供此验证方式，请选择其他方式。"
        case .invalidInput: "请填写有效的验证码或密码。"
        case .requestRejected: "学校未接受本次设备验证请求。"
        case .rejected: "学校未接受设备密钥请求。"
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

    /// 来源系统中的原始标识。
    public let sourceIdentifier: String
    /// 与服务交互使用的客户端标识。
    public let userAgent: String
    /// 指定注册设备的应用名称，省略时使用默认标识。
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

/// 设备解绑结果，区分已移除和仍需验证。
public enum PasskeyRemovalOutcome: Sendable {
    /// 已移除绑定。
    case removed
    /// 需继续完成验证，关联值给出本次挑战允许的方式和账号提示。
    case verificationRequired(PasskeyRegistrationChallenge)
}
