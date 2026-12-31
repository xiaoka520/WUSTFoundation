import Foundation

/// 培养方案页面、表格或内容大小校验失败。
public enum TrainingPlanError: Error, Equatable, Sendable, LocalizedError {
    /// 培养方案地址无效。
    case invalidURL
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 培养方案请求被转到非预期页面。
    case unexpectedRedirect
    /// 培养方案查询需要有效的教务会话。
    case authenticationRequired
    /// 培养方案页面无法按 UTF-8 解码。
    case invalidEncoding
    /// 页面中未找到当前支持的培养方案正文及课程表。
    case planNotFound
    /// 培养方案缺少标题。
    case titleNotFound
    /// 培养方案表格结构不符合预期，未返回可能错位的数据。
    case invalidTableStructure
    /// 培养方案表格大小或嵌套层数超出解析范围。
    case contentTooLarge

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: return "培养方案查询需要有效的教务会话。"
        case .invalidURL: return "培养方案地址无效。"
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
