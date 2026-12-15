import Foundation

public enum ExamError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL
    case invalidResponse
    case responseTooLarge
    case unexpectedStatusCode(Int)
    case unexpectedRedirect
    case authenticationRequired
    case invalidEncoding
    case formNotFound
    case unsupportedForm
    case invalidQuery
    case invalidFormEncoding
    case tableNotFound
    case invalidTableStructure
    case unsupportedPagination
    case selectionNotReflected

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "考试安排查询地址无效。"
        case .responseTooLarge: return "考试安排页面超过大小限制。"
        case .invalidResponse: return "考试安排响应无效。"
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
