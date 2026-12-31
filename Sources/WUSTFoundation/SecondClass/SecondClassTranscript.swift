import Foundation

/// 按类别汇总的第二课堂学分与评价。
public struct SecondClassTranscript: Codable, Hashable, Sendable {
    /// 本次查询可用的分类。
    public let categories: [SecondClassCreditCategory]
    /// 已取得的学分。
    public let earnedCredits: Decimal
    /// 当前教学评价数据。
    public let evaluation: String
}

/// 单个第二课堂类别的总学分和分项要求。
public struct SecondClassCreditCategory: Codable, Hashable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 供界面展示的名称。
    public let name: String
    /// 培养要求规定的学分。
    public let requiredCredits: Decimal
    /// 已取得的学分。
    public let earnedCredits: Decimal
    /// 该类别下的分项要求。
    public let requirements: [SecondClassCreditRequirement]
}

/// 一项必修或选修要求及其实际获得学分。
public struct SecondClassCreditRequirement: Codable, Hashable, Sendable {
    /// 区分必修学分和选修学分。
    public enum Kind: String, Codable, Sendable {
        /// 必修类别。
        case required
        /// 选修类别。
        case elective
    }

    /// 当前记录所属的业务类型。
    public let kind: Kind
    /// 培养要求规定的学分。
    public let requiredCredits: Decimal
    /// 已取得的学分。
    public let earnedCredits: Decimal

    /// 距离满足要求仍需取得的学分。
    public var remainingCredits: Decimal { max(0, requiredCredits - earnedCredits) }
    /// 当前任务是否已完成。
    public var isCompleted: Bool { earnedCredits >= requiredCredits }
}

/// 学工会话验证、成绩请求或学分解析失败。
public enum SecondClassError: Error, Equatable, Sendable, LocalizedError {
    /// 学工系统应用初始化或成绩查询仍未通过认证。
    case authenticationRequired
    /// 统一认证要求登录第二课堂。
    case loginForm
    /// 学校要求额外验证。
    case verificationRequired
    /// 学校未识别第二课堂登录地址。
    case casServiceNotRegistered
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 第二课堂跳转到了非预期地址。
    case unexpectedRedirect
    /// 服务拒绝请求，关联值保留返回的拒绝信息，禁止直接记录。
    case rejected(String)

    /// 供调用方展示的本地化错误说明。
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
        }
    }
}
