import Foundation

extension WUSTLoginClient {
    public func fetchExamQueryOptions() async throws -> ExamQueryOptions {
        try await withUndergraduateSession(authenticationFailure: Self.isExamAuthenticationFailure) { cookie, session in
            let info = try await StudentInfoService().fetchStudentInfo(cookie: cookie, using: session)
            return try await ExamService().fetchQueryOptions(cookie: cookie, studentID: info.studentID, using: session)
        }
    }

    public func fetchExamSchedule(query: ExamQuery) async throws -> ExamSchedule {
        try await withUndergraduateSession(authenticationFailure: Self.isExamAuthenticationFailure) { cookie, session in
            try await ExamService().fetchExamSchedule(query: query, cookie: cookie, using: session)
        }
    }

    private nonisolated static func isExamAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? ExamError else { return false }
        return error == .authenticationRequired
    }
}
