import Foundation

extension WUSTLoginClient {
    /// Only the official login form can trigger one student-affairs renewal.
    public func fetchSecondClassTranscript(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> SecondClassTranscript {
        try await siteRead(.secondClass, renew: renewSession) { try await $0.fetchSecondClassTranscript() }
    }

    public func fetchSecondClassTranscript() async throws -> SecondClassTranscript {
        try await withSiteSession { session in
            try await SecondClassService().fetchTranscript(using: session)
        }
    }
}
