import Foundation

/// Internal transport failures are translated to each service's existing public errors.
enum HTTPError: Error, Equatable {
    case invalidResponse
    case unacceptableStatus(Int)
    case unexpectedRedirect
    case responseTooLarge
    case invalidEncoding
}
