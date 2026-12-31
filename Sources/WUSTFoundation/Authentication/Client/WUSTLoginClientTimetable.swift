import Foundation

extension WUSTLoginClient {
    /// 读取教务系统允许查询的学期，保留服务端学期标识。
    public func fetchAcademicTerms() async throws -> AcademicTermList {
        do { return try await fetchAcademicTermsCore() }
        catch { throw WUSTOperation.timetable.outward(error) }
    }

    func fetchAcademicTermsCore() async throws -> AcademicTermList {
        let verified = verifiedReads
        let service = TimetableService()
        let (options, entry) = try await teachingRead(authenticationFailure: Self.isTimetableAuthenticationFailure) { cookie, session in
            let info: StudentInfo
            if let verified { info = verified.info }
            else { info = try await self.checkedStudentInfo(cookie: cookie, using: session) }
            let entry = try await service.fetchEntry(cookie: cookie, using: session)
            return (service.academicTerms(entry: entry, studentID: info.studentID), entry)
        }
        if let verified, verifiedReads?.verifiedAt == verified.verifiedAt {
            sessions.reads?.timetable = entry
        }
        return options
    }

    /// 查询课表。使用学期选项中的标识，解析失败时保留上次成功的结果。
    public func fetchTimetable(
        term: AcademicTerm,
        maxWeek: Int = 30,
        maxSection: Int = 12
    ) async throws -> Timetable {
        do { return try await fetchTimetableCore(term: term, maxWeek: maxWeek, maxSection: maxSection) }
        catch { throw WUSTOperation.timetable.outward(error) }
    }

    func fetchTimetableCore(
        term: AcademicTerm,
        maxWeek: Int = 30,
        maxSection: Int = 12
    ) async throws -> Timetable {
        guard maxWeek > 0, maxSection > 0 else {
            throw TimetableError.invalidNumberList
        }
        let prepared = verifiedReads?.timetable
        sessions.reads?.timetable = nil
        return try await teachingRead(authenticationFailure: Self.isTimetableAuthenticationFailure) { cookie, session in
            let service = TimetableService(maxWeek: maxWeek, maxSection: maxSection)
            let entry: TimetableService.Entry
            if let prepared { entry = prepared }
            else { entry = try await service.fetchEntry(cookie: cookie, using: session) }
            return try await service.fetchTimetable(term: term, entry: entry, cookie: cookie, using: session)
        }
    }

    /// 按校历日期查询教学周。省略日期时使用当前日期。
    public func fetchTeachingCalendar(on date: AcademicDate? = nil) async throws -> TeachingCalendar {
        do { return try await fetchTeachingCalendarCore(on: date) }
        catch { throw WUSTOperation.timetable.outward(error) }
    }

    func fetchTeachingCalendarCore(on date: AcademicDate? = nil) async throws -> TeachingCalendar {
        let referenceDate: AcademicDate
        if let date {
            referenceDate = date
        } else {
            referenceDate = try AcademicDate.today()
        }
        return try await teachingRead(authenticationFailure: Self.isTimetableAuthenticationFailure) { cookie, session in
            try await TeachingCalendarService().fetchTeachingCalendarCore(
                on: referenceDate,
                cookie: cookie,
                using: session
            )
        }
    }

    private nonisolated static func isTimetableAuthenticationFailure(_ error: any Error) -> Bool {
        guard let error = error as? TimetableError else { return false }
        return error == .authenticationRequired
    }
}
