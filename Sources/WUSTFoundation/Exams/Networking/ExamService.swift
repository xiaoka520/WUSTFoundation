import Foundation

/// 使用教务会话获取考试查询选项及考试安排。
public struct ExamService: Sendable {
    /// 创建使用已有教务会话读取考试安排的服务。
    public init() {}

    /// 读取当前教务会话可用的考试查询条件。提交查询时保留服务端返回的标识。
    public func fetchQueryOptions(cookie: String, studentID: String? = nil, using session: URLSession) async throws -> ExamQueryOptions {
        do { return try await fetchQueryOptionsCore(cookie: cookie, studentID: studentID, using: session) }
        catch { throw WUSTOperation.exam.outward(error) }
    }

    func fetchQueryOptionsCore(cookie: String, studentID: String? = nil, using session: URLSession) async throws -> ExamQueryOptions {
        let options = try await fetchForm(cookie: cookie, using: session).options
        return queryOptions(options: options, studentID: studentID)
    }

    func queryOptions(options: ExamQueryOptions, studentID: String?) -> ExamQueryOptions {
        let filter = AdmissionTermFilter(studentID: studentID)
        let terms = options.terms.filter { filter.includes($0.id) }
        let selected = options.selectedTermID.flatMap { id in
            terms.contains { $0.id == id } ? id : nil
        }
        return ExamQueryOptions(terms: terms, categories: options.categories,
                                selectedTermID: selected, selectedCategoryID: options.selectedCategoryID)
    }

    /// 按提供的考试查询条件读取安排。结构异常时抛出错误，不能视为没有考试。
    public func fetchExamSchedule(query: ExamQuery, cookie: String, using session: URLSession) async throws -> ExamSchedule {
        do { return try await fetchExamScheduleCore(query: query, cookie: cookie, using: session) }
        catch { throw WUSTOperation.exam.outward(error) }
    }

    func fetchExamScheduleCore(query: ExamQuery, cookie: String, using session: URLSession) async throws -> ExamSchedule {
        let form = try await fetchForm(cookie: cookie, using: session)
        return try await fetchExamSchedule(query: query, form: form, cookie: cookie, using: session)
    }

    func fetchExamSchedule(query: ExamQuery, form: ExamForm, cookie: String, using session: URLSession) async throws -> ExamSchedule {
        let factory = ExamRequestFactory()
        let listURL = try factory.listURL()
        let cookies = session.configuration.httpCookieStorage?.cookies(for: listURL) ?? []
        let currentCookie = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"] ?? cookie
        let request = try factory.makeQueryRequest(query: query, form: form, cookie: currentCookie)
        let html = try await ExamPageLoader().fetch(request, using: session)
        return try ExamParser().parse(from: html, query: query)
    }

    func fetchForm(cookie: String, using session: URLSession) async throws -> ExamForm {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExamError.authenticationRequired
        }
        let request = try ExamRequestFactory().makeEntryRequest(cookie: cookie)
        let html = try await ExamPageLoader().fetch(request, using: session)
        return try ExamFormParser().parse(from: html)
    }
}
