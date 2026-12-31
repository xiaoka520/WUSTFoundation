import Foundation

/// 使用教务会话读取学分进度并按选项过滤分类。
public struct CreditProgressService: Sendable {
    /// 创建使用调用方教务会话的学分查询服务。
    public init() {}

    /// 读取学分分类和课程明细。默认隐藏要求和已获学分均为零的分类。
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
        catch WUSTFailureReason.unexpectedContent {
            // The teaching HTML loader rejects a JSON body even when HTTP and MIME look successful.
            throw WUSTOperation.credits.issue(.unexpectedContent, "creditPage")
        }
        return try CreditProgressParser().parse(from: html, includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories)
    }
}
