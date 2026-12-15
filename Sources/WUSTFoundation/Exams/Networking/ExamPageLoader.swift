import Foundation

struct ExamPageLoader: Sendable {
    func fetch(_ request: URLRequest, using session: URLSession) async throws -> String {
        do {
            let page = try await TeachingPageLoader().fetch(request, using: session)
            return page.html
        } catch TeachingPageLoader.Failure.authenticationRequired {
            throw ExamError.authenticationRequired
        } catch let error as HTTPError {
            switch error {
            case .unacceptableStatus(let status): throw ExamError.unexpectedStatusCode(status)
            case .unexpectedRedirect: throw ExamError.unexpectedRedirect
            case .invalidEncoding: throw ExamError.invalidEncoding
            case .responseTooLarge: throw ExamError.responseTooLarge
            case .invalidResponse: throw ExamError.invalidResponse
            }
        }
    }
}
