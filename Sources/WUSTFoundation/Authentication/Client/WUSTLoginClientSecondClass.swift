import Foundation

extension WUSTLoginClient {
    /// Only the official login form can trigger one student-affairs renewal.
    public func fetchSecondClassTranscript(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> SecondClassTranscript {
        let expectedVersion = version
        do {
            return try await fetchSecondClassTranscript()
        } catch SecondClassError.loginForm {
            try checkActive(expectedVersion)
            let renewed = try await renewSession(.secondClass)
            try Task.checkCancellation()
            return try await renewed.fetchSecondClassTranscript()
        }
    }

    public func fetchSecondClassTranscript() async throws -> SecondClassTranscript {
        try await withSiteSession { session in
            try await SecondClassService().fetchTranscript(using: session)
        }
    }
}
