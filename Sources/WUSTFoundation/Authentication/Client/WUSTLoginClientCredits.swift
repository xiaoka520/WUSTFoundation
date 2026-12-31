import Foundation

extension WUSTLoginClient {
    public func fetchCreditProgress(includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        do { return try await fetchCreditProgressCore(includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories) }
        catch { throw WUSTOperation.credits.outward(error) }
    }

    func fetchCreditProgressCore(includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        try await withUndergraduateSessionCore(authenticationFailure: Self.isCreditProgressAuthenticationFailure) { cookie, session in
            try await CreditProgressService().fetchCreditProgressCore(cookie: cookie, using: session,
                                                                  includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories)
        }
    }

    private nonisolated static func isCreditProgressAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? CreditProgressError else { return false }
        return error == .authenticationRequired
    }
}
