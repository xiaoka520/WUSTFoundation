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

public enum WUSTLoginClientError: Error {
    case invalidConfiguration
    case operationInProgress
    case verificationNotPending
    case notAuthenticated
    case teachingSessionUnavailable
    case studentIDMismatch
}
