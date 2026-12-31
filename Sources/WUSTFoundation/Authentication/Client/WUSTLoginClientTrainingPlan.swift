import Foundation

extension WUSTLoginClient {
    public func fetchTrainingPlan() async throws -> TrainingPlan {
        do { return try await fetchTrainingPlanCore() }
        catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    func fetchTrainingPlanCore() async throws -> TrainingPlan {
        try await withUndergraduateSessionCore(authenticationFailure: Self.isTrainingPlanAuthenticationFailure) { cookie, session in
            try await TrainingPlanService().fetchTrainingPlanCore(cookie: cookie, using: session)
        }
    }

    private nonisolated static func isTrainingPlanAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? TrainingPlanError else { return false }
        return error == .authenticationRequired
    }
}
