import Foundation

/// 失败所属的校园服务。
public enum WUSTService: Sendable {
    /// 统一身份认证。
    case authentication
    /// 校园卡服务。
    case campusCard
    /// 智能洗衣服务。
    case smartLaundry
    /// 外语学习服务。
    case weLearn
    /// 校园个人中心。
    case personalCenter
    /// 第二课堂。
    case secondClass
    /// 智慧树。
    case zhihuishu
    /// 雨课堂。
    case yuketang
    /// 教务服务。
    case teaching
    /// 校园班车。
    case campusShuttle
    /// 超星学习平台。
    case chaoxing
    /// 图书馆服务。
    case library
    /// 通知公告服务。
    case notices
    /// 程序设计类实验辅助教学平台。
    case pta
    /// 洗衣与热水服务。
    case laundry
    /// 饮水设备服务。
    case utility
    /// 希冀学习服务。
    case educg
    /// 通用网络传输。
    case network
}
/// 诊断事件与失败记录中的具体业务操作。
public enum WUSTOperation: Sendable {
    /// 查询课程实验和任务。
    case educgTasks
    /// 建立学习服务会话。
    case educgLogin
    /// 查询饮水设备状态。
    case utilityRead
    /// 修改饮水设备状态。
    case utilityChange
    /// 查询设备或订单。
    case deviceRead
    /// 修改设备或订单状态。
    case deviceChange
    /// 读取教学评价。
    case evaluation
    /// 保存或提交教学评价。
    case evaluationChange
    /// 教务服务。
    case teaching
    /// 建立一卡通会话。
    case cardLogin
    /// 查询校园班车。
    case shuttle
    /// 查询超星消息或课程任务。
    case inbox
    /// 查询学分进度。
    case credits
    /// 考试。
    case exam
    /// 查询成绩。
    case grade
    /// 读取课表。
    case timetable
    /// 查询培养方案。
    case trainingPlan
    /// 查询图书馆记录。
    case libraryPage
    /// 查询通知列表或详情。
    case notice
    /// 查询题集任务。
    case ptaTasks
    /// 建立题集服务会话。
    case ptaLogin
    /// 热水结算与支付。
    case showerPayment
    /// 建立设备服务会话。
    case deviceLogin
    /// 建立连接和传输数据。
    case transport
    /// 登录学校账号。
    case login
    /// 请求发送验证码。
    case sendCode
    /// 提交用户提供的验证码。
    case submitCode
    /// 查询一卡通余额。
    case balance
    /// 查询一卡通交易流水。
    case transactions
    /// 查询拾卡记录。
    case pickupRecords
    /// 刷新当前服务凭证。
    case refresh
    /// 保存更新后的会话快照。
    case saveSnapshot
    /// 登记通行密钥。
    case registerPasskey
    /// 找回校园账号密码。
    case recoverPassword
    /// 建立洗衣服务会话。
    case laundryLogin
    /// 查询洗衣门店或设备。
    case laundryDiscovery
    /// 查询洗衣订单。
    case laundryOrder
    /// 修改洗衣设备或订单状态。
    case laundryChange
    /// 建立外语学习平台会话。
    case weLearnLogin
    /// 读取外语学习任务。
    case weLearnTasks
    /// 读取个人资料。
    case personalProfile
    /// 读取校园身份码。
    case identityCode
    /// 读取第二课堂成绩单。
    case secondClassTranscript
    /// 建立智慧树会话。
    case zhihuishuLogin
    /// 查询智慧树课程与任务。
    case zhihuishuCourses
    /// 建立雨课堂会话。
    case yuketangLogin
    /// 查询雨课堂个人资料。
    case yuketangProfile
    /// 查询一卡通业务数据。
    case cardQuery
    /// 修改一卡通业务数据。
    case cardChange
    /// 当前操作所属的服务。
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
/// 请求处理过程中发生失败的阶段。
public enum WUSTFailureStage: Sendable {
    /// 建立连接和传输数据。
    case transport
    /// 识别状态码、页面和内容类型。
    case response
    /// 解码字段和验证格式。
    case decoding
    /// 验证业务状态及数据一致性。
    case business
    /// 凭据或状态持久化。
    case persistence
}
/// 用于按类展示或统计失败的稳定分类。
public enum WUSTErrorCategory: Sendable {
    /// 连接、传输和网络配置异常。
    case network
    /// 服务可用性或响应状态问题。
    case service
    /// 统一身份认证。
    case authentication
    /// 响应结构或业务数据不符合预期。
    case data
    /// 业务规则导致的失败。
    case business
    /// 本地存储读写问题。
    case storage
}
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
    /// 本机无法使用该通行密钥。
    case localKeyUnavailable = "auth.014"
    /// 当前无法使用通行密钥登录。
    case passkeyUnavailable = "auth.015"
    /// 免密协议未生效，请检查签约状态。
    case agreementRequired = "business.005"
    /// 需要完成图形验证。
    case captchaRequired = "auth.013"
    /// 存在多个匹配项，请重新选择。
    case ambiguous = "data.010"
    /// 本次会话已被替换，请重新加载。
    case staleSession = "session.006"
    /// 子系统返回了登录表单，请恢复该服务的会话。
    case siteLogin = "session.004"
    /// 尚未建立教务系统会话。
    case teachingUnavailable = "session.005"
    /// 需要输入验证码才能继续登录。
    case codeRequired = "auth.011"
    /// 动态码验证次数已达上限，请改用其他可用方式。
    case otpLimit = "auth.012"
    /// 一卡通密码验证失败。
    case cardPassword = "card.008"
    /// 滑块校验未完成。
    case sliderRejected = "auth.008"
    /// 请求配置与现有代理冲突。
    case proxyConflict = "net.005"
    /// 当前无法建立 IPv4 连接。
    case ipv4Unavailable = "net.006"
    /// 网络连接失败。
    case network = "net.001"
    /// 请求超时。
    case timeout = "net.002"
    /// 服务返回了非预期跳转。
    case redirect = "net.003"
    /// 响应超出大小限制。
    case tooLarge = "net.004"
    /// 未单独分类的异常 HTTP 状态码。
    case http = "http.001"
    /// 请求未通过身份验证。
    case unauthorized = "http.401"
    /// 服务拒绝访问。
    case forbidden = "http.403"
    /// 请求过于频繁，请稍后再试。
    case limited = "http.429"
    /// 服务器暂时不可用。
    case server = "http.500"
    /// 服务正在维护。
    case maintenance = "service.001"
    /// 接口意外返回登录页。
    case loginPage = "service.002"
    /// 需要在官方页面完成验证。
    case gateway = "service.003"
    /// 服务返回空白内容。
    case empty = "data.001"
    /// 响应内容类型不符合预期。
    case unexpectedContent = "data.002"
    /// 响应缺少必要字段。
    case missing = "data.003"
    /// 必要字段为 null。
    case null = "data.004"
    /// 响应字段类型不匹配。
    case type = "data.005"
    /// 响应格式错误。
    case format = "data.006"
    /// 返回数据不一致。
    case inconsistent = "data.007"
    /// 账号或密码错误。
    case credentials = "auth.001"
    /// 账号已冻结或锁定。
    case frozen = "auth.002"
    /// 本次验证已过期。
    case challengeExpired = "auth.003"
    /// 验证码不正确。
    case wrongCode = "auth.004"
    /// 当前验证方式不可用。
    case unavailableMethod = "auth.005"
    /// 学校未确认发送验证码。
    case sendFailed = "auth.006"
    /// 登录未完成。
    case incomplete = "auth.007"
    /// 一卡通访问凭证已过期。
    case accessExpired = "card.001"
    /// 缺少一卡通刷新凭证。
    case noRefresh = "card.002"
    /// 一卡通刷新凭证被拒绝。
    case refreshRejected = "card.003"
    /// 未获取到有效的校园卡余额。
    case missingBalance = "card.004"
    /// 一卡通拒绝了请求。
    case rejected = "card.005"
    /// 新凭证仅在本次会话中可用，保存失败。
    case saveFailed = "storage.001"
    /// 子系统会话已失效。
    case expired = "session.001"
    /// 会话与当前账号不匹配。
    case accountMismatch = "session.002"
    /// 前一次操作尚未完成。
    case busy = "session.003"
    /// 请检查输入参数。
    case input = "business.001"
    /// 服务拒绝了本次操作。
    case denied = "business.002"
    /// 当前服务或功能不可用。
    case unavailable = "business.003"
    /// 未确认操作结果，请先查询状态，勿重复提交。
    case unconfirmed = "business.004"
    /// 列表数据不完整。
    case partial = "data.008"
    /// 未绑定宿舍房间。
    case noRoom = "card.006"
    /// 未获取到有效读数。
    case noReading = "card.007"
    /// 图片数据无效。
    case invalidImage = "data.009"
    /// 新密码未通过学校校验。
    case passwordRejected = "auth.009"
    /// 当前验证步骤已失效。
    case staleStep = "auth.010"
    /// 无法访问已保存的凭证。
    case storageUnavailable = "storage.002"
    /// 操作未完成，请提供诊断编号。
    case unexpected = "sdk.001"
}

/// 具体失败原因，保留身份验证、网络和业务等子分类。
public enum WUSTFailureReason: Sendable, Equatable {
    /// 身份验证失败或需要进一步操作的原因。
    public enum Authentication: Sendable {
        /// 滑块校验未完成。
        case sliderRejected
        /// 账号或密码错误。
        case credentials
        /// 账号已冻结或锁定。
        case frozen
        /// 本次验证已过期。
        case challengeExpired
        /// 验证码不正确。
        case wrongCode
        /// 当前验证方式不可用。
        case unavailableMethod
        /// 学校未确认发送验证码。
        case sendFailed
        /// 登录未完成。
        case incomplete
    }
    /// 一卡通凭证刷新、余额查询或操作被拒的原因。
    public enum CampusCard: Sendable {
        /// 一卡通访问凭证已过期。
        case accessExpired
        /// 缺少一卡通刷新凭证。
        case noRefresh
        /// 一卡通刷新凭证被拒绝。
        case refreshRejected
        /// 未获取到有效的校园卡余额。
        case missingBalance
        /// 一卡通拒绝了请求。
        case rejected
    }
    /// 服务端的业务限制、会话状态或未确认的写入结果。
    public enum Business: Sendable {
        /// 子系统会话已失效。
        case expired
        /// 会话与当前账号不匹配。
        case accountMismatch
        /// 前一次操作尚未完成。
        case busy
        /// 请检查输入参数。
        case input
        /// 服务拒绝了本次操作。
        case denied
        /// 当前服务或功能不可用。
        case unavailable
        /// 未确认操作结果，请先查询状态，勿重复提交。
        case unconfirmed
        /// 本机无法使用该通行密钥。
        case localKeyUnavailable
        /// 当前无法使用通行密钥登录。
        case passkeyUnavailable
        /// 免密协议未生效，请检查签约状态。
        case agreementRequired
        /// 需要完成图形验证。
        case captchaRequired
        /// 存在多个匹配项，请重新选择。
        case ambiguous
        /// 本次会话已被替换，请重新加载。
        case staleSession
        /// 子系统返回了登录表单，请恢复该服务的会话。
        case siteLogin
        /// 尚未建立教务系统会话。
        case teachingUnavailable
        /// 需要输入验证码才能继续登录。
        case codeRequired
        /// 动态码验证次数已达上限，请改用其他可用方式。
        case otpLimit
        /// 一卡通密码验证失败。
        case cardPassword
        /// 列表数据不完整。
        case partial
        /// 未绑定宿舍房间。
        case noRoom
        /// 未获取到有效读数。
        case noReading
        /// 图片数据无效。
        case invalidImage
        /// 新密码未通过学校校验。
        case passwordRejected
        /// 当前验证步骤已失效。
        case staleStep
        /// 无法访问已保存的凭证。
        case storageUnavailable
    }
    /// 业务处理未完成，关联值为具体原因。
    case business(Business)
    /// 身份验证失败，关联值为具体原因。
    case authentication(Authentication)
    /// 一卡通业务失败，关联值为具体原因。
    case campusCard(CampusCard)
    /// 网络配置无法用于本次请求。
    case configuration(WUSTNetworkError)
    /// 网络请求失败，关联值保留 URLError 错误码。
    case network(URLError.Code)
    /// 服务返回非预期响应，关联值为 HTTP 状态码。
    case http(Int)
    /// 服务返回了非预期跳转。
    case redirect
    /// 响应超出大小限制。
    case tooLarge
    /// 服务正在维护。
    case maintenance
    /// 需要在官方页面完成验证。
    case gateway
    /// 接口意外返回登录页。
    case loginPage
    /// 服务返回空白内容。
    case empty
    /// 响应内容类型不符合预期。
    case unexpectedContent
    /// 响应缺少必要字段。
    case missing
    /// 必要字段为 null。
    case null
    /// 响应字段类型不匹配。
    case type
    /// 响应格式错误。
    case format
    /// 返回数据不一致。
    case inconsistent
    /// 新凭证仅在本次会话中可用，保存失败。
    case saveFailed
    /// 操作未完成，请提供诊断编号。
    case unexpected

    /// 跨版本稳定的失败标识，适合分支处理和统计。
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
    /// 跨版本稳定的错误码。
    var code: WUSTErrorCode { get }
    /// 用于分类展示和统计的错误类别。
    var category: WUSTErrorCategory { get }
    /// 调用方可采取的恢复动作，不会自动执行。
    var recovery: WUSTRecoveryAction { get }
    /// 发生失败的校园服务。
    var service: WUSTService { get }
    /// 失败时正在执行的操作。
    var operation: WUSTOperation { get }
    /// 该操作中检测到失败的阶段。
    var stage: WUSTFailureStage { get }
    /// 关联本次调用与脱敏诊断事件的标识。
    var diagnosticID: UUID { get }
}

/// 服务调用的结构化失败。用 ``code`` 分支处理错误，向用户显示本地化描述。
/// 捕获取消时应直接退出当前任务，避免触发登录或再次提交。
public struct WUSTFailure: WUSTError, Equatable {
    /// 触发本条记录的业务操作。
    public let operation: WUSTOperation
    /// 导致当前结果的具体原因。
    public let reason: WUSTFailureReason
    /// 用于关联同一次操作中多条诊断事件的标识。
    public let diagnosticID: UUID
    /// 经过筛选的字段路径，可能为空。路径不含响应字段的值。
    public let fieldPath: [String]
    /// 校验所需的字段类型。解码器没有提供类型时为 nil。
    public let expectedField: WUSTDiagnosticEvent.FieldKind?
    /// 失败字段的实际类型，不保留原始内容。
    public let actualField: WUSTDiagnosticEvent.FieldKind?
    /// 超星消息列表解析中断的具体原因，不包含翻页游标。
    public let inboxReason: ChaoxingInboxResponseIssue.Reason?
    /// 超星消息列表发生异常的页码，从 1 开始。
    public let inboxPage: Int?
    /// Only returned to the caller after order creation. Never included in diagnostics.
    public let pendingPayment: LaundryPaymentBinding?
    /// The server's bounded resend delay. Never schedules a retry on its own.
    public let retryAfterSeconds: Int?
    private let submissionEvidence: SubmissionOutcome?

    init(operation: WUSTOperation, reason: WUSTFailureReason, diagnosticID: UUID,
         fieldPath: [String], pendingPayment: LaundryPaymentBinding? = nil, retryAfterSeconds: Int? = nil,
         submissionEvidence: SubmissionOutcome? = nil,
         expectedField: WUSTDiagnosticEvent.FieldKind? = nil, actualField: WUSTDiagnosticEvent.FieldKind? = nil,
         inboxReason: ChaoxingInboxResponseIssue.Reason? = nil, inboxPage: Int? = nil) {
        self.operation = operation
        self.reason = reason
        self.diagnosticID = diagnosticID
        self.fieldPath = fieldPath
        self.expectedField = expectedField
        self.actualField = actualField
        self.inboxReason = inboxReason
        self.inboxPage = inboxPage
        self.pendingPayment = pendingPayment
        self.submissionEvidence = submissionEvidence
        self.retryAfterSeconds = retryAfterSeconds.flatMap { (0...86400).contains($0) ? $0 : nil }
    }

    var diagnosticCopy: Self {
        Self(operation: operation, reason: reason, diagnosticID: diagnosticID, fieldPath: fieldPath,
             submissionEvidence: submissionEvidence, expectedField: expectedField, actualField: actualField,
             inboxReason: inboxReason, inboxPage: inboxPage)
    }
    /// 当前操作所属的服务。
    public var service: WUSTService { operation.service }
    /// 跨版本稳定的失败标识，适合分支处理和统计。
    public var code: WUSTErrorCode { reason.code }
    /// 当前操作所处的阶段。
    public var stage: WUSTFailureStage {
        switch reason {
        case .configuration, .network: .transport
        case .saveFailed, .business(.storageUnavailable): .persistence
        case .missing, .null, .type, .format: .decoding
        case .authentication, .campusCard, .business, .inconsistent: .business
        default: .response
        }
    }
    /// 供调用方分组展示和统计的错误类别。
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
    /// 支付或设备写入失败后的处理依据。只读查询和其他业务返回 nil。
    public enum SubmissionOutcome: Sendable, Equatable {
        /// 输入、凭据或本地条件未满足，操作未能提交。
        case notSubmitted
        /// 服务端明确拒绝请求。
        case rejected
        /// 缺少可靠回执。按原订单或设备查询，不能推断操作失败。
        case unknown
    }

    /// 网络中断不代表服务端没有执行请求。只在明确失败时给出确定结论。
    public var submissionOutcome: SubmissionOutcome? {
        switch operation {
        case .deviceChange, .utilityChange, .showerPayment, .cardChange, .laundryChange, .evaluationChange: break
        default: return nil
        }
        if pendingPayment != nil { return .unknown }
        if let submissionEvidence { return submissionEvidence }
        switch reason {
        case .configuration, .business(.input), .business(.busy), .business(.staleSession),
             .business(.accountMismatch), .business(.unavailable), .business(.ambiguous),
             .business(.invalidImage), .business(.staleStep):
            return .notSubmitted
        case .business(.denied), .business(.agreementRequired), .business(.expired),
             .business(.cardPassword), .campusCard(.rejected), .campusCard(.accessExpired),
             .http(400), .http(401), .http(403), .http(404), .http(405), .http(422), .http(429):
            return .rejected
        default: return .unknown
        }
    }

    /// 调用方可采取的恢复动作，不会自动执行。
    public var recovery: WUSTRecoveryAction {
        if submissionOutcome == .unknown { return .checkResult }
        if submissionOutcome != nil {
            switch reason {
            case .network, .http(429), .http(500...599), .maintenance: return .none
            default: break
            }
        }
        // A lost response to a write must never be treated as permission to submit again.
        if operation == .registerPasskey || operation == .recoverPassword {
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
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? { code.message }
    /// 表示可稍后重试或先刷新凭证。调用方仍需判断操作能否安全重放。
    public var isRetryable: Bool { submissionOutcome == nil && (recovery == .retryLater || recovery == .refreshSession) }
    /// 调用方是否需要重新认证。
    public var requiresReauthentication: Bool { recovery == .authenticateService }
    /// 恢复操作是否需要用户参与。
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
