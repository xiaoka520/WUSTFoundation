import Foundation

extension WUSTLoginClient {
    public func fetchSecondClassTranscript() async throws -> SecondClassTranscript {
        try await withSiteSession { session in
            try await SecondClassService().fetchTranscript(using: session)
        }
    }
}
