import Foundation

extension WUSTLoginClient {
    /// The host supplies its credential policy and storage. WF retries once with the
    /// renewed client after both portal SSO attempts require authentication.
    public func fetchCampusShuttleSchedule(
        renewSession: (@Sendable () async throws -> WUSTLoginClient)? = nil
    ) async throws -> CampusShuttleSchedule {
        if let renewSession {
            return try await siteRead(.campusShuttle, renew: { _ in try await renewSession() }) {
                try await $0.fetchCampusShuttleSchedule()
            }
        }
        let service = CampusShuttleService(diagnostics: sessionDiagnostics)
        return try await withSiteSession { session in
            try await service.fetchSchedule(using: session)
        }
    }
}
