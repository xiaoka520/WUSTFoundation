import Foundation

public struct GradeService: Sendable {
    public init() {}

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
