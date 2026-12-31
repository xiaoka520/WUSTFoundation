import Foundation

/// 通过本科教务会话读取成绩选项并查询成绩。
public struct GradeService: Sendable {
    /// 创建使用已有教务会话读取成绩的服务。
    public init() {}

    /// 读取当前教务会话的成绩筛选条件。后续查询应使用页面返回的选项。
    public func fetchQueryOptions(cookie: String, studentID: String? = nil, using session: URLSession) async throws -> GradeQueryOptions {
        do { return try await fetchQueryOptionsCore(cookie: cookie, studentID: studentID, using: session) }
        catch { throw WUSTOperation.grade.outward(error) }
    }

    func fetchQueryOptionsCore(cookie: String, studentID: String? = nil, using session: URLSession) async throws -> GradeQueryOptions {
        let options = try await fetchForm(cookie: cookie, using: session).options
        let filter = AdmissionTermFilter(studentID: studentID)
        let terms = options.terms.filter { filter.includes($0.id) }
        return GradeQueryOptions(terms: terms, courseNatures: options.courseNatures, displayModes: options.displayModes)
    }

    /// 查询符合筛选条件的成绩。解析失败时抛出错误，调用方可继续展示上次成功结果。
    public func fetchGrades(
        query: GradeQuery = GradeQuery(),
        cookie: String,
        using session: URLSession
    ) async throws -> GradeReport {
        do { return try await fetchGradesCore(query: query, cookie: cookie, using: session) }
        catch { throw WUSTOperation.grade.outward(error) }
    }

    func fetchGradesCore(
        query: GradeQuery = GradeQuery(),
        cookie: String,
        using session: URLSession
    ) async throws -> GradeReport {
        let form = try await fetchForm(cookie: cookie, using: session)
        let factory = GradeRequestFactory()
        let listURL = try factory.listURL()
        let cookies = session.configuration.httpCookieStorage?.cookies(for: listURL) ?? []
        let currentCookie = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"] ?? cookie
        let request = try factory.makeQueryRequest(query: query, form: form, cookie: currentCookie)
        let html = try await GradePageLoader().fetch(request, using: session)
        return try GradeParser().parse(from: html, query: query)
    }

    private func fetchForm(cookie: String, using session: URLSession) async throws -> GradeForm {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GradeError.authenticationRequired
        }
        let request = try GradeRequestFactory().makeEntryRequest(cookie: cookie)
        let html = try await GradePageLoader().fetch(request, using: session)
        return try GradeFormParser().parse(from: html)
    }
}
