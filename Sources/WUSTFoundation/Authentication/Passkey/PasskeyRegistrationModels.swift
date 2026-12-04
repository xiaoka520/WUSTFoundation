import Foundation
#if canImport(Darwin)
import Darwin
#endif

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

    public var errorDescription: String? {
        switch self {
        case .browserIdentityUnavailable: "学校浏览器身份初始化未完成，已停止密钥操作。"
        case .invalidOperation: "移除流程不能登记新密钥。"
        case .deviceNotFound: "学校设备列表中未找到当前密钥，请检查学校登记记录。"
        case .invalidApplicationName: "App 名称须为 1–128 字节的可打印 ASCII 文本。"
        case .invalidDeviceName: "设备名称不能为空或超过 64 个字符。"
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

/// Source label only, never proof of credential ownership. One random suffix per operation flow.
public struct PasskeyApplicationIdentity: Sendable {
    public let sourceIdentifier: String
    public let userAgent: String
    public init(applicationName: String) throws {
        let name = applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 128,
              name.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value <= 126 }) else {
            throw PasskeyRegistrationError.invalidApplicationName
        }
        sourceIdentifier = name + "/" + UUID().uuidString.lowercased()
        userAgent = Self.platformUserAgent + " " + sourceIdentifier
    }

    private static var platformUserAgent: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let osVersion = "\(version.majorVersion)_\(version.minorVersion)"
        var hardware = utsname()
        uname(&hardware)
        let model = withUnsafeBytes(of: &hardware.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let isPad = (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? model).hasPrefix("iPad")
        let device = isPad ? "iPad; CPU OS" : "iPhone; CPU iPhone OS"
        return "Mozilla/5.0 (\(device) \(osVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version.majorVersion).0 Mobile/15E148 Safari/604.1"
        #else
        return AuthServerRequestHeaders.userAgent
        #endif
    }

}

public enum PasskeyRemovalOutcome: Sendable {
    case removed
    case verificationRequired(PasskeyRegistrationChallenge)
}
