import Foundation

extension WUSTLoginClient {
    /// 读取唯一的培养方案。如有多份，请调用 fetchTrainingPlans() 选择。
    public func fetchTrainingPlan() async throws -> TrainingPlan {
        do { return try await fetchTrainingPlanCore() }
        catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    func fetchTrainingPlanCore() async throws -> TrainingPlan {
        try await withUndergraduateSessionCore(authenticationFailure: Self.isTrainingPlanAuthenticationFailure) { cookie, session in
            try await TrainingPlanService().fetchTrainingPlanCore(cookie: cookie, using: session)
        }
    }

    /// Use this when a student may have multiple undergraduate plans.
    public func fetchTrainingPlans() async throws -> [TrainingPlan] {
        do {
            return try await withUndergraduateSessionCore(authenticationFailure: Self.isTrainingPlanAuthenticationFailure) { cookie, session in
                try await TrainingPlanService().fetchTrainingPlansCore(cookie: cookie, using: session)
            }
        } catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    private nonisolated static func isTrainingPlanAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? TrainingPlanError else { return false }
        return error == .authenticationRequired
    }
}
