import Foundation

public struct SecondClassTranscript: Codable, Hashable, Sendable {
    public let categories: [SecondClassCreditCategory]
    public let earnedCredits: Decimal
    public let evaluation: String
}

public struct SecondClassCreditCategory: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let requiredCredits: Decimal
    public let earnedCredits: Decimal
    public let requirements: [SecondClassCreditRequirement]
}

public struct SecondClassCreditRequirement: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case required
        case elective
    }

    public let kind: Kind
    public let requiredCredits: Decimal
    public let earnedCredits: Decimal

    public var remainingCredits: Decimal { max(0, requiredCredits - earnedCredits) }
    public var isCompleted: Bool { earnedCredits >= requiredCredits }
}

public enum SecondClassError: Error, Equatable, Sendable, LocalizedError {
    case authenticationRequired
    case loginForm
    case verificationRequired
    case casServiceNotRegistered
    case unexpectedStatusCode(Int)
    case unexpectedRedirect
    case rejected(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .loginForm: return "统一认证要求登录第二课堂。"
        case .verificationRequired: return "学校要求额外验证。"
        case .casServiceNotRegistered: return "学校未识别第二课堂登录地址。"
        case .authenticationRequired: return "学工系统应用初始化或成绩查询仍未通过认证。"
        case .unexpectedStatusCode(let code): return "第二课堂请求失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "第二课堂跳转到了非预期地址。"
        case .rejected(let code):
            let safe = code.range(of: #"\A[A-Za-z0-9_-]{1,32}\z"#, options: .regularExpression) != nil ? code : "未知"
            return "第二课堂拒绝查询（业务码 \(safe)）。"
        case .invalidResponse: return "第二课堂成绩单响应格式无法识别。"
        }
    }
}
