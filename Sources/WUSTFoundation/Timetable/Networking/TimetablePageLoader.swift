import Foundation

struct TimetablePageLoader: Sendable {
    func fetch(_ request: URLRequest, using session: URLSession) async throws -> (html: String, url: URL) {
        do {
            let page = try await TeachingPageLoader().fetch(request, using: session)
            return (page.html, page.url)
        } catch TeachingPageLoader.Failure.authenticationRequired {
            throw TimetableError.authenticationRequired
        } catch let error as HTTPError {
            switch error {
            case .unacceptableStatus(let status): throw TimetableError.unexpectedStatusCode(status)
            case .unexpectedRedirect: throw TimetableError.unexpectedRedirect
            case .invalidEncoding: throw TimetableError.invalidEncoding
            case .responseTooLarge: throw TimetableError.responseTooLarge
            case .invalidResponse: throw TimetableError.invalidResponse
            }
        }
    }
}
