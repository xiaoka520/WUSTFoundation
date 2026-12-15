import Foundation

public enum LibraryPayloadFailure: Error, Equatable, Sendable, LocalizedError {
    case invalidStatistics
    case invalidBooklists
    case invalidJSON
    case invalidCode
    case missingData
    case invalidRecord
    case invalidLoan
    case invalidList
    case invalidPageFields
    case pageMismatch
    case inconsistentPageCount
    case inconsistentItemCount

    public var errorDescription: String? {
        switch self {
        case .invalidStatistics: "图书馆借阅统计缺少有效的借阅数量。"
        case .invalidBooklists: "图书馆书单列表格式无效。"
        case .invalidJSON: "无法解析图书馆返回的 JSON。"
        case .invalidCode: "图书馆响应中的业务码无效。"
        case .missingData: "图书馆响应缺少业务数据。"
        case .invalidRecord: "图书馆记录格式无效。"
        case .invalidLoan: "图书馆借阅记录字段无效。"
        case .invalidList: "图书馆响应缺少有效的条目列表。"
        case .invalidPageFields: "图书馆分页字段缺失或无效。"
        case .pageMismatch: "图书馆返回的页码或每页数量与请求不一致。"
        case .inconsistentPageCount: "图书馆总页数与记录总数不一致。"
        case .inconsistentItemCount: "图书馆当前页条目数与记录总数不一致。"
        }
    }
}

public enum LibraryError: Error, Equatable, Sendable, LocalizedError {
    case invalidURL
    case invalidResponse
    case unexpectedStatusCode(Int)
    case unexpectedRedirect
    case casServiceNotRegistered
    /// A local session is required or a low-level library request was unauthenticated.
    case authenticationRequired
    /// The one allowed silent sign-in did not establish usable library access.
    case ssoFailed(LibrarySSOFailure)
    case invalidEncoding
    case invalidPayload
    case payloadFailure(LibraryPayloadFailure)
    case invalidPagination
    case invalidBooklistID
    case serviceRejected(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "图书馆请求地址无效。"
        case .invalidResponse: return "图书馆返回了无效响应。"
        case .unexpectedStatusCode(let code): return "图书馆请求失败（HTTP \(code)）。"
        case .unexpectedRedirect: return "图书馆请求跳转到非预期地址。"
        case .casServiceNotRegistered: return "图书馆 CAS 服务地址未注册，请更新登录配置。"
        case .ssoFailed(let reason):
            switch reason {
            case .loginForm: return "学校统一认证返回了登录表单，请在学校页面登录图书馆。"
            case .secondaryVerification: return "学校要求二次验证，请在学校页面完成。"
            case .gatewayVerification: return "学校要求网关验证，请在学校页面完成。"
            case .unrecognizedPage: return "统一认证返回了无法识别的页面。"
            case .httpStatus(let status): return "图书馆认证请求返回 HTTP \(status)。"
            case .missingLibrarySession: return "已跳回图书馆，但未建立读者会话。"
            case .statisticsRejected: return "图书馆未接受当前会话，无法读取借阅统计。"
            case .queryRejected: return "借阅统计验证成功，但图书馆拒绝了后续查询。"
            }
        case .authenticationRequired: return "图书馆会话未建立或已失效。"
        case .invalidEncoding: return "图书馆响应编码无效。"
        case .payloadFailure(let reason): return reason.localizedDescription
        case .invalidPayload: return "图书馆响应结构无法识别。"
        case .invalidPagination: return "图书馆分页参数无效。"
        case .invalidBooklistID: return "图书馆书单 ID 无效。"
        case .serviceRejected(let code): return "图书馆业务接口拒绝请求（业务码 \(code)）。"
        }
    }
}

/// Describes the observed stage only. No raw HTML, account identifiers or URLs.
public enum LibrarySSOFailure: Equatable, Sendable {
    case loginForm
    case secondaryVerification
    case gatewayVerification
    case unrecognizedPage
    case httpStatus(Int)
    case missingLibrarySession
    case statisticsRejected
    case queryRejected
}
