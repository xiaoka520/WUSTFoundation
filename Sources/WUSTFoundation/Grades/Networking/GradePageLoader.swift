import Foundation

struct GradePageLoader: Sendable {
    func fetch(_ request: URLRequest, using session: URLSession) async throws -> String {
        do {
            let page = try await TeachingPageLoader().fetch(request, using: session)
            return page.html
        } catch TeachingPageLoader.Failure.authenticationRequired {
            throw GradeError.authenticationRequired
        } catch let error as HTTPError {
            switch error {
            case .unacceptableStatus(let status): throw GradeError.unexpectedStatusCode(status)
            case .unexpectedRedirect: throw GradeError.unexpectedRedirect
            case .invalidEncoding: throw GradeError.invalidEncoding
            case .invalidResponse, .responseTooLarge: throw GradeError.invalidResponse
            }
        }
    }
}
