import Foundation

extension WUSTLoginClient {
    public func fetchGradeQueryOptions() async throws -> GradeQueryOptions {
        try await withUndergraduateSession(authenticationFailure: Self.isGradeAuthenticationFailure) { cookie, session in
            let info = try await StudentInfoService().fetchStudentInfo(cookie: cookie, using: session)
            return try await GradeService().fetchQueryOptions(cookie: cookie, studentID: info.studentID, using: session)
        }
    }

    public func fetchGrades(query: GradeQuery = GradeQuery()) async throws -> GradeReport {
        try await withUndergraduateSession(authenticationFailure: Self.isGradeAuthenticationFailure) { cookie, session in
            try await GradeService().fetchGrades(query: query, cookie: cookie, using: session)
        }
    }

    private nonisolated static func isGradeAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? GradeError else { return false }
        return error == .authenticationRequired
    }
}
