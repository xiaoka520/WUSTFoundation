import Foundation

public struct ExamService: Sendable {
    public init() {}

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
