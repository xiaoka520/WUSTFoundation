import Foundation

extension WUSTLoginClient {
    /// 获取成绩查询可用的学期、课程性质和展示方式。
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

    /// 使用当前教务会话查询成绩。课程名或学期与结果不符时抛出错误。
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
