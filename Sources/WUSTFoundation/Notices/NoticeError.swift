import Foundation

/// 通知查询、日期筛选、页面解析或附件下载错误。
public enum NoticeError: Error, Equatable, LocalizedError {
    /// 通知地址无效。
    case invalidURL
    /// 该地址不在当前通知接口支持的页面范围内，请查看原文。
    case unsupportedURL
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 通知跳转到了非预期页面。
    case unexpectedRedirect
    /// 该通知需要学校身份认证，请通过原文入口登录查看。
    case authenticationRequired
    /// 通知页面编码无法识别。
    case invalidEncoding
    /// 没有识别到通知列表，不将此响应当作正常空列表。
    case listNotFound
    /// 没有识别到通知标题。
    case titleNotFound
    /// 没有识别到通知正文。
    case bodyNotFound
    /// 通知没有可识别的有效发布日期，已拒绝返回。
    case missingPublicationDate
    /// 通知发布日期被当前规则排除，已拒绝返回正文。
    case filteredPublicationDate
    /// 日期过滤配置无效。
    case invalidDatePolicy
    /// PDF 下载的容量配置无效。
    case invalidConfiguration
    /// 服务器没有返回可识别的 PDF 原文件。
    case invalidDocument
    /// PDF 原文件超过当前允许的容量，未截取或返回部分文件。
    case documentTooLarge

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "通知地址无效。"
        case .unsupportedURL: return "该地址不在当前通知接口支持的页面范围内，请查看原文。"
        case .unexpectedStatusCode(let code): return "通知请求失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "通知跳转到了非预期页面。"
        case .authenticationRequired: return "该通知需要学校身份认证，请通过原文入口登录查看。"
        case .invalidEncoding: return "通知页面编码无法识别。"
        case .listNotFound: return "没有识别到通知列表，不将此响应当作正常空列表。"
        case .titleNotFound: return "没有识别到通知标题。"
        case .bodyNotFound: return "没有识别到通知正文。"
        case .missingPublicationDate: return "通知没有可识别的有效发布日期，已拒绝返回。"
        case .filteredPublicationDate: return "通知发布日期被当前规则排除，已拒绝返回正文。"
        case .invalidDatePolicy: return "日期过滤配置无效。"
        case .invalidConfiguration: return "PDF 下载的容量配置无效。"
        case .invalidDocument: return "服务器没有返回可识别的 PDF 原文件。"
        case .documentTooLarge: return "PDF 原文件超过当前允许的容量，未截取或返回部分文件。"
        }
    }
}
