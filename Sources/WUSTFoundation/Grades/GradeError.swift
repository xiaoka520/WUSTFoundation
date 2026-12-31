import Foundation

/// 成绩查询、筛选条件或成绩表解析错误。
public enum GradeError: Error, Equatable, Sendable, LocalizedError {
    /// 成绩查询地址无效。
    case invalidURL
    /// 成绩页面超过大小限制。
    case responseTooLarge
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 成绩查询跳转到了非预期页面。
    case unexpectedRedirect
    /// 成绩查询需要有效的教务会话。
    case authenticationRequired
    /// 成绩页面无法按 UTF-8 解码。
    case invalidEncoding
    /// 未找到成绩查询表单。
    case formNotFound
    /// 成绩查询表单或提交协议不符合预期。
    case unsupportedForm
    /// 成绩查询条件无效，请选择服务器提供的选项。
    case invalidQuery
    /// 成绩查询参数编码失败。
    case invalidFormEncoding
    /// 未找到成绩表格。
    case tableNotFound
    /// 成绩表格结构不符合预期，未返回可能错位的数据。
    case invalidTableStructure
    /// 检测到成绩分页，本版尚未支持该分页结构。
    case unsupportedPagination
    /// 返回成绩的学期或课程名称与查询条件不一致。
    case selectionNotReflected

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "成绩查询地址无效。"
        case .responseTooLarge: return "成绩页面超过大小限制。"
        case .unexpectedStatusCode(let code): return "成绩查询失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "成绩查询跳转到了非预期页面。"
        case .authenticationRequired: return "成绩查询需要有效的教务会话。"
        case .invalidEncoding: return "成绩页面无法按 UTF-8 解码。"
        case .formNotFound: return "未找到成绩查询表单。"
        case .unsupportedForm: return "成绩查询表单或提交协议不符合预期。"
        case .invalidQuery: return "成绩查询条件无效，请选择服务器提供的选项。"
        case .invalidFormEncoding: return "成绩查询参数编码失败。"
        case .tableNotFound: return "未找到成绩表格。"
        case .invalidTableStructure: return "成绩表格结构不符合预期，未返回可能错位的数据。"
        case .unsupportedPagination: return "检测到成绩分页，本版尚未支持该分页结构。"
        case .selectionNotReflected: return "返回成绩的学期或课程名称与查询条件不一致。"
        }
    }
}
