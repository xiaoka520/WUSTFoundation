import Foundation

public enum WUSTLoginResult: Sendable {
    case authenticated(cookie: String)
    /// School sign-in is usable. The teaching session still needs to be established.
    case schoolAuthenticated
    case loginRequired
}

public enum WUSTLoginClientError: Error {
    case invalidConfiguration
    case operationInProgress
    case verificationNotPending
    case notAuthenticated
    case teachingSessionUnavailable
    case studentIDMismatch
}
