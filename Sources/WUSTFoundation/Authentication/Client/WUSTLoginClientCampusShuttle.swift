import Foundation

extension WUSTLoginClient {
    public func fetchCampusShuttleSchedule() async throws -> CampusShuttleSchedule {
        let service = CampusShuttleService(diagnostics: sessionDiagnostics)
        return try await withSiteSession { session in
            try await service.fetchSchedule(using: session)
        }
    }
}
