import Foundation

public enum WUSTService: Sendable { case authentication, campusCard, smartLaundry, weLearn, personalCenter, secondClass, zhihuishu, yuketang, teaching, campusShuttle, chaoxing, library, notices, pta, laundry, utility, educg, network }
public enum WUSTOperation: Sendable {
    case educgTasks, educgLogin, utilityRead, utilityChange, deviceRead, deviceChange, evaluation, evaluationChange
    case teaching, cardLogin, shuttle, inbox, credits, exam, grade, timetable, trainingPlan, libraryPage, notice, ptaTasks, ptaLogin, showerPayment, deviceLogin, transport
    case login, sendCode, submitCode, balance, transactions, pickupRecords, refresh, saveSnapshot
    case registerPasskey, recoverPassword, laundryLogin, laundryDiscovery, laundryOrder, laundryChange
    case weLearnLogin, weLearnTasks, personalProfile, identityCode, secondClassTranscript
    case zhihuishuLogin, zhihuishuCourses, yuketangLogin, yuketangProfile, cardQuery, cardChange
    public var service: WUSTService {
        switch self {
        case .educgTasks, .educgLogin: .educg
        case .utilityRead, .utilityChange: .utility
        case .deviceRead, .deviceChange: .laundry
        case .evaluation, .evaluationChange, .teaching, .credits, .exam, .grade, .timetable, .trainingPlan: .teaching
        case .cardLogin: .campusCard
        case .shuttle: .campusShuttle
        case .inbox: .chaoxing
        case .libraryPage: .library
        case .notice: .notices
        case .ptaTasks, .ptaLogin: .pta
        case .showerPayment, .deviceLogin: .laundry
        case .transport: .network
        case .login, .sendCode, .submitCode: .authentication
        case .registerPasskey, .recoverPassword: .authentication
        case .laundryLogin, .laundryDiscovery, .laundryOrder, .laundryChange: .smartLaundry
        case .weLearnLogin, .weLearnTasks: .weLearn
        case .personalProfile, .identityCode: .personalCenter
        case .secondClassTranscript: .secondClass
        case .zhihuishuLogin, .zhihuishuCourses: .zhihuishu
        case .yuketangLogin, .yuketangProfile: .yuketang
        case .balance, .transactions, .pickupRecords, .refresh, .saveSnapshot, .cardQuery, .cardChange: .campusCard
        }
    }
}
public enum WUSTFailureStage: Sendable { case transport, response, decoding, business, persistence }
public enum WUSTErrorCategory: Sendable { case network, service, authentication, data, business, storage }
/// SDK 完成本次请求允许的恢复步骤后，调用方可采取的下一步。
public enum WUSTRecoveryAction: Sendable {
    /// 等待服务恢复，遵守服务端的等待时间。仅重试可安全重放的请求。
    case retryLater
    /// 通过账号会话管理器刷新当前服务凭证。
    case refreshSession
    /// 请求目标服务的认证。优先复用已登录的校园会话。
    case authenticateService
    /// 保留当前验证流程，等待用户输入验证码。
    case enterCode
    /// 在浏览器中完成验证。
    case verifyInBrowser
    /// 重试保存已刷新的凭证，继续使用内存中的有效凭证。
    case retrySaving
    /// 查询原操作的最终状态。禁止直接重放写入。
    case checkResult
    /// 没有通用恢复步骤。检查错误原因后再决定如何处理。
    case none
}

/// Wire identifiers are independent of Swift type names. Never recycle a retired value.
public enum WUSTErrorCode: String, CaseIterable, Sendable {
    case localKeyUnavailable = "auth.014", passkeyUnavailable = "auth.015", agreementRequired = "business.005"
    case captchaRequired = "auth.013", ambiguous = "data.010", staleSession = "session.006"
    case siteLogin = "session.004", teachingUnavailable = "session.005"
    case codeRequired = "auth.011", otpLimit = "auth.012", cardPassword = "card.008"
    case sliderRejected = "auth.008"
    case proxyConflict = "net.005", ipv4Unavailable = "net.006"
    case network = "net.001", timeout = "net.002", redirect = "net.003", tooLarge = "net.004"
    case http = "http.001", unauthorized = "http.401", forbidden = "http.403", limited = "http.429"
    case server = "http.500", maintenance = "service.001", loginPage = "service.002", gateway = "service.003"
    case empty = "data.001", unexpectedContent = "data.002", missing = "data.003", null = "data.004"
    case type = "data.005", format = "data.006", inconsistent = "data.007"
    case credentials = "auth.001", frozen = "auth.002", challengeExpired = "auth.003"
    case wrongCode = "auth.004", unavailableMethod = "auth.005", sendFailed = "auth.006", incomplete = "auth.007"
    case accessExpired = "card.001", noRefresh = "card.002", refreshRejected = "card.003"
    case missingBalance = "card.004", rejected = "card.005", saveFailed = "storage.001"
    case expired = "session.001"
    case accountMismatch = "session.002"
    case busy = "session.003"
    case input = "business.001"
    case denied = "business.002"
    case unavailable = "business.003"
    case unconfirmed = "business.004"
    case partial = "data.008"
    case noRoom = "card.006"
    case noReading = "card.007"
    case invalidImage = "data.009"
    case passwordRejected = "auth.009"
    case staleStep = "auth.010"
    case storageUnavailable = "storage.002"
    case unexpected = "sdk.001"
}

public enum WUSTFailureReason: Sendable, Equatable {
    public enum Authentication: Sendable { case sliderRejected, credentials, frozen, challengeExpired, wrongCode, unavailableMethod, sendFailed, incomplete }
    public enum CampusCard: Sendable { case accessExpired, noRefresh, refreshRejected, missingBalance, rejected }
    public enum Business: Sendable {
        case expired, accountMismatch, busy, input, denied, unavailable, unconfirmed
        case localKeyUnavailable, passkeyUnavailable, agreementRequired
        case captchaRequired, ambiguous, staleSession
        case siteLogin, teachingUnavailable, codeRequired, otpLimit, cardPassword
        case partial, noRoom, noReading, invalidImage, passwordRejected, staleStep, storageUnavailable
    }
    case business(Business)
    case authentication(Authentication), campusCard(CampusCard)
    case configuration(WUSTNetworkError)
    case network(URLError.Code), http(Int), redirect, tooLarge, maintenance, gateway, loginPage
    case empty, unexpectedContent, missing, null, type, format, inconsistent, saveFailed, unexpected

    public var code: WUSTErrorCode {
        switch self {
        case .business(let reason):
            switch reason {
            case .localKeyUnavailable: .localKeyUnavailable
            case .passkeyUnavailable: .passkeyUnavailable
            case .agreementRequired: .agreementRequired
            case .captchaRequired: .captchaRequired
            case .ambiguous: .ambiguous
            case .staleSession: .staleSession
            case .siteLogin: .siteLogin
            case .teachingUnavailable: .teachingUnavailable
            case .codeRequired: .codeRequired
            case .otpLimit: .otpLimit
            case .cardPassword: .cardPassword
            case .expired: .expired
            case .accountMismatch: .accountMismatch
            case .busy: .busy
            case .input: .input
            case .denied: .denied
            case .unavailable: .unavailable
            case .unconfirmed: .unconfirmed
            case .partial: .partial
            case .noRoom: .noRoom
            case .noReading: .noReading
            case .invalidImage: .invalidImage
            case .passwordRejected: .passwordRejected
            case .staleStep: .staleStep
            case .storageUnavailable: .storageUnavailable
            }
        case .authentication(let reason):
            switch reason {
            case .sliderRejected: .sliderRejected
            case .credentials: .credentials
            case .frozen: .frozen
            case .challengeExpired: .challengeExpired
            case .wrongCode: .wrongCode
            case .unavailableMethod: .unavailableMethod
            case .sendFailed: .sendFailed
            case .incomplete: .incomplete
            }
        case .campusCard(let reason):
            switch reason {
            case .accessExpired: .accessExpired
            case .noRefresh: .noRefresh
            case .refreshRejected: .refreshRejected
            case .missingBalance: .missingBalance
            case .rejected: .rejected
            }
        case .configuration(.conflictingProxyConfiguration): .proxyConflict
        case .configuration(.ipv4TransportUnavailable): .ipv4Unavailable
        case .network(let code): code == .timedOut ? .timeout : .network
        case .http(401): .unauthorized
        case .http(403): .forbidden
        case .http(429): .limited
        case .http(500...599): .server
        case .http: .http
        case .redirect: .redirect
        case .tooLarge: .tooLarge
        case .maintenance: .maintenance
        case .gateway: .gateway
        case .loginPage: .loginPage
        case .empty: .empty
        case .unexpectedContent: .unexpectedContent
        case .missing: .missing
        case .null: .null
        case .type: .type
        case .format: .format
        case .inconsistent: .inconsistent
        case .saveFailed: .saveFailed
        case .unexpected: .unexpected
        }
    }
}

/// 调用方使用稳定的错误码判断原因，使用诊断 ID 关联同一次操作的事件。
public protocol WUSTError: LocalizedError, Sendable {
    var code: WUSTErrorCode { get }
    var category: WUSTErrorCategory { get }
    var recovery: WUSTRecoveryAction { get }
    var service: WUSTService { get }
    var operation: WUSTOperation { get }
    var stage: WUSTFailureStage { get }
    var diagnosticID: UUID { get }
}

/// 服务调用的结构化失败。用 ``code`` 分支处理错误，向用户显示本地化描述。
/// 捕获取消时应直接退出当前任务，避免触发登录或再次提交。
public struct WUSTFailure: WUSTError, Equatable {
    public let operation: WUSTOperation
    public let reason: WUSTFailureReason
    public let diagnosticID: UUID
    /// 经过筛选的字段路径，可能为空。路径不含响应字段的值。
    public let fieldPath: [String]
    /// Only returned to the caller after order creation. Never included in diagnostics.
    public let pendingPayment: LaundryPaymentBinding?
    /// The server's bounded resend delay. Never schedules a retry on its own.
    public let retryAfterSeconds: Int?

    init(operation: WUSTOperation, reason: WUSTFailureReason, diagnosticID: UUID,
         fieldPath: [String], pendingPayment: LaundryPaymentBinding? = nil, retryAfterSeconds: Int? = nil) {
        self.operation = operation
        self.reason = reason
        self.diagnosticID = diagnosticID
        self.fieldPath = fieldPath
        self.pendingPayment = pendingPayment
        self.retryAfterSeconds = retryAfterSeconds.flatMap { (0...86400).contains($0) ? $0 : nil }
    }

    var diagnosticCopy: Self {
        Self(operation: operation, reason: reason, diagnosticID: diagnosticID, fieldPath: fieldPath)
    }
    public var service: WUSTService { operation.service }
    public var code: WUSTErrorCode { reason.code }
    public var stage: WUSTFailureStage {
        switch reason {
        case .configuration, .network: .transport
        case .saveFailed, .business(.storageUnavailable): .persistence
        case .missing, .null, .type, .format: .decoding
        case .authentication, .campusCard, .business, .inconsistent: .business
        default: .response
        }
    }
    public var category: WUSTErrorCategory {
        switch reason {
        case .configuration, .network: .network
        case .authentication, .gateway, .loginPage, .campusCard(.accessExpired), .campusCard(.refreshRejected), .campusCard(.noRefresh): .authentication
        case .saveFailed, .business(.storageUnavailable): .storage
        case .business(.localKeyUnavailable), .business(.passkeyUnavailable),
             .business(.captchaRequired), .business(.staleSession), .business(.siteLogin), .business(.teachingUnavailable), .business(.codeRequired), .business(.otpLimit), .business(.cardPassword),
             .business(.expired), .business(.accountMismatch), .business(.staleStep): .authentication
        case .business(.ambiguous), .business(.partial), .business(.invalidImage): .data
        case .business: .business
        case .missing, .null, .type, .format, .inconsistent, .empty, .unexpectedContent, .campusCard(.missingBalance): .data
        case .campusCard: .business
        default: .service
        }
    }
    public var recovery: WUSTRecoveryAction {
        // A lost response to a write must never be treated as permission to submit again.
        if operation == .deviceChange || operation == .utilityChange || operation == .evaluationChange || operation == .showerPayment || operation == .cardChange || operation == .laundryChange || operation == .registerPasskey || operation == .recoverPassword {
            switch reason {
            case .network, .http(500...599), .empty, .unexpectedContent, .format, .missing, .null, .type:
                return .checkResult
            default: break
            }
        }
        return switch reason {
        case .network(.timedOut), .network(.networkConnectionLost), .network(.notConnectedToInternet),
             .maintenance, .http(429), .http(500), .http(502), .http(503), .http(504): .retryLater
        case .business(.captchaRequired), .business(.codeRequired): .enterCode
        case .business(.expired), .business(.siteLogin): .authenticateService
        case .business(.unconfirmed): .checkResult
        case .campusCard(.accessExpired): .refreshSession
        case .campusCard(.noRefresh), .campusCard(.refreshRejected), .authentication(.challengeExpired),
             .authentication(.credentials): .authenticateService
        case .authentication(.wrongCode): .enterCode
        case .gateway, .authentication(.unavailableMethod): .verifyInBrowser
        case .saveFailed: .retrySaving
        default: .none
        }
    }
    public var errorDescription: String? { code.message }
    /// 表示可稍后重试或先刷新凭证。调用方仍需判断操作能否安全重放。
    public var isRetryable: Bool { recovery == .retryLater || recovery == .refreshSession }
    public var requiresReauthentication: Bool { recovery == .authenticateService }
    public var requiresUserInteraction: Bool {
        switch recovery {
        case .enterCode, .verifyInBrowser, .authenticateService: true
        default: code == .frozen || code == .input || code == .passwordRejected || code == .agreementRequired || code == .cardPassword || code == .proxyConflict
        }
    }
}

extension WUSTErrorCode {
    var message: String {
        switch self {
        case .localKeyUnavailable: "本机无法使用该通行密钥。"
        case .passkeyUnavailable: "当前无法使用通行密钥登录。"
        case .agreementRequired: "免密协议未生效，请检查签约状态。"
        case .captchaRequired: "需要完成图形验证。"
        case .ambiguous: "存在多个匹配项，请重新选择。"
        case .staleSession: "本次会话已被替换，请重新加载。"
        case .siteLogin: "子系统返回了登录表单，请恢复该服务的会话。"
        case .teachingUnavailable: "尚未建立教务系统会话。"
        case .codeRequired: "需要输入验证码才能继续登录。"
        case .otpLimit: "动态码验证次数已达上限，请改用其他可用方式。"
        case .cardPassword: "一卡通密码验证失败。"
        case .proxyConflict: WUSTNetworkError.conflictingProxyConfiguration.localizedDescription
        case .ipv4Unavailable: WUSTNetworkError.ipv4TransportUnavailable.localizedDescription
        case .network: "网络连接失败。"
        case .timeout: "请求超时。"
        case .redirect: "服务返回了非预期跳转。"
        case .tooLarge: "响应超出大小限制。"
        case .maintenance: "服务正在维护。"
        case .gateway: "需要在官方页面完成验证。"
        case .loginPage: "接口意外返回登录页。"
        case .limited: "请求过于频繁，请稍后再试。"
        case .unauthorized: "请求未通过身份验证。"
        case .forbidden: "服务拒绝访问。"
        case .server: "服务器暂时不可用。"
        case .http: "服务返回异常状态。"
        case .empty: "服务返回空白内容。"
        case .unexpectedContent: "响应内容类型不符合预期。"
        case .missing: "响应缺少必要字段。"
        case .null: "必要字段为 null。"
        case .type: "响应字段类型不匹配。"
        case .format: "响应格式错误。"
        case .inconsistent: "返回数据不一致。"
        case .sliderRejected: "滑块校验未完成。"
        case .credentials: "账号或密码错误。"
        case .frozen: "账号已冻结或锁定。"
        case .challengeExpired: "本次验证已过期。"
        case .wrongCode: "验证码不正确。"
        case .unavailableMethod: "当前验证方式不可用。"
        case .sendFailed: "学校未确认发送验证码。"
        case .incomplete: "登录未完成。"
        case .accessExpired: "一卡通访问凭证已过期。"
        case .noRefresh: "缺少一卡通刷新凭证。"
        case .refreshRejected: "一卡通刷新凭证被拒绝。"
        case .missingBalance: "未获取到有效的校园卡余额。"
        case .rejected: "一卡通拒绝了请求。"
        case .saveFailed: "新凭证仅在本次会话中可用，保存失败。"
        case .expired: "子系统会话已失效。"
        case .accountMismatch: "会话与当前账号不匹配。"
        case .busy: "前一次操作尚未完成。"
        case .input: "请检查输入参数。"
        case .denied: "服务拒绝了本次操作。"
        case .unavailable: "当前服务或功能不可用。"
        case .unconfirmed: "未确认操作结果，请先查询状态，勿重复提交。"
        case .partial: "列表数据不完整。"
        case .noRoom: "未绑定宿舍房间。"
        case .noReading: "未获取到有效读数。"
        case .invalidImage: "图片数据无效。"
        case .passwordRejected: "新密码未通过学校校验。"
        case .staleStep: "当前验证步骤已失效。"
        case .storageUnavailable: "无法访问已保存的凭证。"
        case .unexpected: "操作未完成，请提供诊断编号。"
        }
    }
}
