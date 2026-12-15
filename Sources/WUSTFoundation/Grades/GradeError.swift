import Foundation

public enum GradeError: Error, Equatable, Sendable, LocalizedError {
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
        case .invalidURL: return "成绩查询地址无效。"
        case .responseTooLarge: return "成绩页面超过大小限制。"
        case .invalidResponse: return "成绩查询响应无效。"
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
        case .selectionNotReflected: return "返回成绩的开课学期与请求不一致。"
        }
    }
}
