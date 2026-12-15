import Foundation

public enum TrainingPlanError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL
    case invalidResponse
    case unexpectedStatusCode(Int)
    case unexpectedRedirect
    case authenticationRequired
    case invalidEncoding
    case planNotFound
    case titleNotFound
    case invalidTableStructure
    case contentTooLarge

    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: return "培养方案查询需要有效的教务会话。"
        case .invalidURL: return "培养方案地址无效。"
        case .invalidResponse: return "培养方案响应无效。"
        case .unexpectedStatusCode(let code): return "培养方案请求失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "培养方案请求被转到非预期页面。"
        case .invalidEncoding: return "培养方案页面无法按 UTF-8 解码。"
        case .planNotFound: return "页面中未找到当前支持的培养方案正文及课程表。"
        case .titleNotFound: return "培养方案缺少标题。"
        case .invalidTableStructure: return "培养方案表格结构不符合预期，未返回可能错位的数据。"
        case .contentTooLarge: return "培养方案表格大小或嵌套层数超出解析范围。"
        }
    }
}
