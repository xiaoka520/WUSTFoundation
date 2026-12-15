import Foundation

public enum WUSTLoginResult: Sendable {
    case authenticated(cookie: String)
    /// School sign-in is usable. The teaching session still needs to be established.
    case schoolAuthenticated
    case loginRequired

    /// School authentication succeeded, whether or not teaching is currently available.
    public var isSignedIn: Bool {
        switch self {
        case .authenticated, .schoolAuthenticated: true
        case .loginRequired: false
        }
    }

    public var isTeachingReady: Bool {
        if case .authenticated = self { return true }
        return false
    }
}

public enum WUSTLoginClientError: Error, LocalizedError {
    case invalidConfiguration
    case operationInProgress
    case verificationNotPending
    case staleVerification
    case verificationMethodMismatch
    case notAuthenticated
    case teachingSessionUnavailable
    case studentIDMismatch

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
