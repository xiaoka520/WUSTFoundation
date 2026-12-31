import Foundation

extension WUSTLoginClient {
    /// Only the official login form can trigger one student-affairs renewal.
    public func fetchSecondClassTranscript(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> SecondClassTranscript {
        do { return try await fetchSecondClassTranscriptCore(renewSession: renewSession) }
        catch { throw WUSTOperation.secondClassTranscript.outward(error) }
    }

    func fetchSecondClassTranscriptCore(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> SecondClassTranscript {
        try await siteRead(.secondClass, renew: renewSession) { try await $0.fetchSecondClassTranscriptCore() }
    }

    public func fetchSecondClassTranscript() async throws -> SecondClassTranscript {
        do { return try await fetchSecondClassTranscriptCore() }
        catch { throw WUSTOperation.secondClassTranscript.outward(error) }
    }

    func fetchSecondClassTranscriptCore() async throws -> SecondClassTranscript {
        try await withSiteSession { session in
            try await SecondClassService().fetchTranscriptCore(using: session)
        }
    }
}
