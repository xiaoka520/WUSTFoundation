import Foundation

extension WUSTLoginClient {
    /// The host supplies its credential policy and storage. WF retries once with the
    /// renewed client after both portal SSO attempts require authentication.
    public func fetchCampusShuttleSchedule(
        renewSession: (@Sendable () async throws -> WUSTLoginClient)? = nil
    ) async throws -> CampusShuttleSchedule {
        let service = CampusShuttleService(diagnostics: sessionDiagnostics)
        do {
            return try await withSiteSession { session in
                try await service.fetchSchedule(using: session)
            }
        } catch CampusShuttleError.authenticationRequired {
            guard let renewSession else { throw CampusShuttleError.authenticationRequired }
            try Task.checkCancellation()
            let renewed = try await renewSession()
            try Task.checkCancellation()
            return try await renewed.fetchCampusShuttleSchedule()
        }
    }
}
