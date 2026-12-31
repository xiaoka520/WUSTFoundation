import Foundation

extension WUSTLoginClient {
    /// 读取当前可选的考试查询条件。
    public func fetchExamQueryOptions() async throws -> ExamQueryOptions {
        do { return try await fetchExamQueryOptionsCore() }
        catch { throw WUSTOperation.exam.outward(error) }
    }

    func fetchExamQueryOptionsCore() async throws -> ExamQueryOptions {
        let verified = verifiedReads
        let service = ExamService()
        let (options, entry) = try await teachingRead(authenticationFailure: Self.isExamAuthenticationFailure) { cookie, session in
            let info: StudentInfo
            if let verified { info = verified.info }
            else { info = try await self.checkedStudentInfo(cookie: cookie, using: session) }
            let entry = try await service.fetchForm(cookie: cookie, using: session)
            return (service.queryOptions(options: entry.options, studentID: info.studentID), entry)
        }
        if let verified, verifiedReads?.verifiedAt == verified.verifiedAt {
            sessions.reads?.exams = entry
        }
        return options
    }

    /// 查询考试安排。查询成功但无记录时保留空结果。
    public func fetchExamSchedule(query: ExamQuery) async throws -> ExamSchedule {
        do { return try await fetchExamScheduleCore(query: query) }
        catch { throw WUSTOperation.exam.outward(error) }
    }

    func fetchExamScheduleCore(query: ExamQuery) async throws -> ExamSchedule {
        let prepared = verifiedReads?.exams
        sessions.reads?.exams = nil
        return try await teachingRead(authenticationFailure: Self.isExamAuthenticationFailure) { cookie, session in
            let service = ExamService()
            let entry: ExamForm
            if let prepared { entry = prepared }
            else { entry = try await service.fetchForm(cookie: cookie, using: session) }
            return try await service.fetchExamSchedule(query: query, form: entry, cookie: cookie, using: session)
        }
    }

    private nonisolated static func isExamAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? ExamError else { return false }
        return error == .authenticationRequired
    }
}
