import Foundation

public struct CreditProgressService: Sendable {
    public init() {}

    public func fetchCreditProgress(cookie: String, using session: URLSession,
                                    includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        do { return try await fetchCreditProgressCore(cookie: cookie, using: session, includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories) }
        catch { throw WUSTOperation.credits.outward(error) }
    }

    func fetchCreditProgressCore(cookie: String, using session: URLSession,
                                    includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CreditProgressError.authenticationRequired
        }
        guard let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/xxwcqk/xxwcqk_idxOnzh.do") else {
            throw CreditProgressError.invalidURL
        }
        let request = SiteConfiguration.teaching.request(url: url, cookie: cookie)
        let html: String
        do { html = try await TeachingPageLoader().fetch(request, using: session).html }
        catch TeachingPageLoader.Failure.authenticationRequired { throw CreditProgressError.authenticationRequired }
        return try CreditProgressParser().parse(from: html, includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories)
    }
}
