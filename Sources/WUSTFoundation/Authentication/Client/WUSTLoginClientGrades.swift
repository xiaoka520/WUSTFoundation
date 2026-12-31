import Foundation

extension WUSTLoginClient {
    public func fetchGradeQueryOptions() async throws -> GradeQueryOptions {
        do { return try await fetchGradeQueryOptionsCore() }
        catch { throw WUSTOperation.grade.outward(error) }
    }

    func fetchGradeQueryOptionsCore() async throws -> GradeQueryOptions {
        try await withUndergraduateSessionCore(authenticationFailure: Self.isGradeAuthenticationFailure) { cookie, session in
            let info = try await self.checkedStudentInfo(cookie: cookie, using: session)
            return try await GradeService().fetchQueryOptionsCore(cookie: cookie, studentID: info.studentID, using: session)
        }
    }

    public func fetchGrades(query: GradeQuery = GradeQuery()) async throws -> GradeReport {
        do { return try await fetchGradesCore(query: query) }
        catch { throw WUSTOperation.grade.outward(error) }
    }

    func fetchGradesCore(query: GradeQuery = GradeQuery()) async throws -> GradeReport {
        try await withUndergraduateSessionCore(authenticationFailure: Self.isGradeAuthenticationFailure) { cookie, session in
            try await GradeService().fetchGradesCore(query: query, cookie: cookie, using: session)
        }
    }

    private nonisolated static func isGradeAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? GradeError else { return false }
        return error == .authenticationRequired
    }
}
