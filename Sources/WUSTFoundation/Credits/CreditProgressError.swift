import Foundation

public enum CreditProgressError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL
    case invalidResponse
    case unexpectedStatusCode(Int)
    case unexpectedRedirect
    case authenticationRequired
    case invalidEncoding
    case tableNotFound(String)
    case invalidTableStructure(String)
    case invalidNumber(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "学分查询地址无效。"
        case .invalidResponse: return "学分查询响应无效。"
        case .unexpectedStatusCode(let code): return "学分查询失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "学分查询跳转到了非预期页面。"
        case .authenticationRequired: return "学分查询需要有效的教务会话。"
        case .invalidEncoding: return "学分完成情况页面无法按 UTF-8 解码。"
        case .tableNotFound(let table): return "未找到学分完成情况表格（\(table)）。"
        case .invalidTableStructure(let table): return "学分完成情况表格结构有变化（\(table)）。"
        case .invalidNumber(let column): return "学分完成情况的“\(column)”列含有无法识别的数值。"
        }
    }
}
