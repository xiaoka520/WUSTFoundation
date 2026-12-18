import Foundation

extension WUSTLoginClient {
    public func fetchCreditProgress(includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        try await withUndergraduateSession(authenticationFailure: Self.isCreditProgressAuthenticationFailure) { cookie, session in
            try await CreditProgressService().fetchCreditProgress(cookie: cookie, using: session,
                                                                  includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories)
        }
    }

    private nonisolated static func isCreditProgressAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? CreditProgressError else { return false }
        return error == .authenticationRequired
    }
}
