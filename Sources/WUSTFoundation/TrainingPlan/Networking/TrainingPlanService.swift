import Foundation

/// 从教务会话读取培养方案页面。
public struct TrainingPlanService: Sendable {
    /// 创建通过本科教务会话读取培养方案的服务。
    public init() {}

    /// 读取唯一培养方案。存在多份方案时请使用 fetchTrainingPlans。
    public func fetchTrainingPlan(cookie: String, using session: URLSession) async throws -> TrainingPlan {
        do { return try await fetchTrainingPlanCore(cookie: cookie, using: session) }
        catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    func fetchTrainingPlanCore(cookie: String, using session: URLSession) async throws -> TrainingPlan {
        try TrainingPlanParser().parseCore(from: await page(cookie: cookie, using: session))
    }

    /// 读取当前会话返回的全部培养方案，保留文档顺序。
    public func fetchTrainingPlans(cookie: String, using session: URLSession) async throws -> [TrainingPlan] {
        do { return try await fetchTrainingPlansCore(cookie: cookie, using: session) }
        catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    func fetchTrainingPlansCore(cookie: String, using session: URLSession) async throws -> [TrainingPlan] {
        try TrainingPlanParser().parseAllCore(from: await page(cookie: cookie, using: session))
    }

    private func page(cookie: String, using session: URLSession) async throws -> String {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TrainingPlanError.authenticationRequired
        }
        guard let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/pyfa/topyfamx") else {
            throw TrainingPlanError.invalidURL
        }
        let request = SiteConfiguration.teaching.request(url: url, cookie: cookie)
        do { return try await TeachingPageLoader().fetch(request, using: session).html }
        catch TeachingPageLoader.Failure.authenticationRequired { throw TrainingPlanError.authenticationRequired }
    }
}
