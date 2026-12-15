import Foundation

public enum NoticeError: Error, Equatable, LocalizedError {
    case invalidURL
    case unsupportedURL
    case invalidResponse
    case unexpectedStatusCode(Int)
    case unexpectedRedirect
    case authenticationRequired
    case invalidEncoding
    case listNotFound
    case titleNotFound
    case bodyNotFound
    case missingPublicationDate
    case filteredPublicationDate
    case invalidDatePolicy
    case invalidConfiguration
    case invalidDocument
    case documentTooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "通知地址无效。"
        case .unsupportedURL: return "该地址不在当前通知接口支持的页面范围内，请查看原文。"
        case .invalidResponse: return "通知站点返回了无效响应。"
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
