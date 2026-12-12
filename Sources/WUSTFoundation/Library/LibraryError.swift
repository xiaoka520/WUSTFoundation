import Foundation

public enum LibraryError: Error, Equatable, Sendable {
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
    case invalidPagination
    case invalidBooklistID
    case serviceRejected(Int)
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
