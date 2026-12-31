import Foundation

/// 学分进度页面读取、表格结构或学分数值错误。
public enum CreditProgressError: Error, Equatable, Sendable, LocalizedError {
    /// 学分查询地址无效。
    case invalidURL
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 学分查询跳转到了非预期页面。
    case unexpectedRedirect
    /// 学分查询需要有效的教务会话。
    case authenticationRequired
    /// 学分完成情况页面无法按 UTF-8 解码。
    case invalidEncoding
    /// 未找到指定名称的学分进度表格。
    case tableNotFound(String)
    /// 关联表格的列结构不符合约定，关联值为表格名称。
    case invalidTableStructure(String)
    /// 学分数据无法解析为数值，关联值为出错的列名。
    case invalidNumber(String)

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "学分查询地址无效。"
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
