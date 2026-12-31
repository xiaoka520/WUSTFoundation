import Foundation

/// 区分校园登录成功、教务会话可用和仍需登录的结果。
public enum WUSTLoginResult: Sendable {
    /// 教务系统可用，关联值为会话凭据，请勿记录。
    case authenticated(cookie: String)
    /// School sign-in is usable. The teaching session still needs to be established.
    case schoolAuthenticated
    /// 需要先完成登录。
    case loginRequired

    /// School authentication succeeded, whether or not teaching is currently available.
    public var isSignedIn: Bool {
        switch self {
        case .authenticated, .schoolAuthenticated: true
        case .loginRequired: false
        }
    }

    /// 是否已取得可供教务查询使用的会话。
    public var isTeachingReady: Bool {
        if case .authenticated = self { return true }
        return false
    }
}

/// 校园会话配置、账号校验和登录流程中的错误。
public enum WUSTLoginClientError: Error, LocalizedError {
    /// 登录配置无效。
    case invalidConfiguration
    /// 上一次登录操作尚未结束，请稍后再试。
    case operationInProgress
    /// 当前没有待完成的验证，请重新发起登录。
    case verificationNotPending
    /// 本次验证已结束或已被替换，请使用最新的验证提示。
    case staleVerification
    /// 当前验证方式不是安全令牌，请先切换验证方式。
    case verificationMethodMismatch
    /// 尚未登录学校账号或登录已失效。
    case notAuthenticated
    /// 尚未建立教务系统会话。
    case teachingSessionUnavailable
    /// 返回的学号与当前账号不一致，请核对登录账号。
    case studentIDMismatch

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: "登录配置无效。"
        case .operationInProgress: "上一次登录操作尚未结束，请稍后再试。"
        case .staleVerification: "本次验证已结束或已被替换，请使用最新的验证提示。"
        case .verificationMethodMismatch: "当前验证方式不是安全令牌，请先切换验证方式。"
        case .verificationNotPending: "当前没有待完成的验证，请重新发起登录。"
        case .notAuthenticated: "尚未登录学校账号或登录已失效。"
        case .teachingSessionUnavailable: "尚未建立教务系统会话。"
        case .studentIDMismatch: "返回的学号与当前账号不一致，请核对登录账号。"
        }
    }
}
