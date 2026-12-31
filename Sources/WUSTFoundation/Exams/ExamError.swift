import Foundation

/// 考试安排查询条件、响应或双表结构错误。
public enum ExamError: Error, Equatable, Sendable, LocalizedError {
    /// 考试安排查询地址无效。
    case invalidURL
    /// 考试安排页面超过大小限制。
    case responseTooLarge
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 考试安排请求跳转到了非预期页面。
    case unexpectedRedirect
    /// 考试安排查询需要有效的教务会话。
    case authenticationRequired
    /// 考试安排页面无法按 UTF-8 解码。
    case invalidEncoding
    /// 未找到考试安排查询表单。
    case formNotFound
    /// 考试安排表单或提交协议不符合预期。
    case unsupportedForm
    /// 考试安排查询条件无效。
    case invalidQuery
    /// 考试安排查询参数编码失败。
    case invalidFormEncoding
    /// 未找到考试安排表格。
    case tableNotFound
    /// 考试安排双表结构不符合预期，未返回可能错位的数据。
    case invalidTableStructure
    /// 检测到考试安排分页，本版尚未支持该分页结构。
    case unsupportedPagination
    /// 考试安排返回的学期与请求不一致。
    case selectionNotReflected

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "考试安排查询地址无效。"
        case .responseTooLarge: return "考试安排页面超过大小限制。"
        case .unexpectedStatusCode(let code): return "考试安排请求失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "考试安排请求跳转到了非预期页面。"
        case .authenticationRequired: return "考试安排查询需要有效的教务会话。"
        case .invalidEncoding: return "考试安排页面无法按 UTF-8 解码。"
        case .formNotFound: return "未找到考试安排查询表单。"
        case .unsupportedForm: return "考试安排表单或提交协议不符合预期。"
        case .invalidQuery: return "考试安排查询条件无效。"
        case .invalidFormEncoding: return "考试安排查询参数编码失败。"
        case .tableNotFound: return "未找到考试安排表格。"
        case .invalidTableStructure: return "考试安排双表结构不符合预期，未返回可能错位的数据。"
        case .unsupportedPagination: return "检测到考试安排分页，本版尚未支持该分页结构。"
        case .selectionNotReflected: return "考试安排返回的学期与请求不一致。"
        }
    }
}
