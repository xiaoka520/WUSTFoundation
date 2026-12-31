import Foundation

/// 从教务页面读取指定参考日期对应的校历。
public struct TeachingCalendarService: Sendable {
    /// 创建从教务系统获取教学周信息的服务。
    public init() {}

    /// 读取教学日历并确定查询日期所在的教学周。日期按学校时区解释。
    public func fetchTeachingCalendar(
        on date: AcademicDate,
        cookie: String,
        using session: URLSession
    ) async throws -> TeachingCalendar {
        do { return try await fetchTeachingCalendarCore(on: date, cookie: cookie, using: session) }
        catch { throw WUSTOperation.timetable.outward(error) }
    }

    func fetchTeachingCalendarCore(
        on date: AcademicDate,
        cookie: String,
        using session: URLSession
    ) async throws -> TeachingCalendar {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TimetableError.authenticationRequired
        }
        let request = try TimetableRequestFactory().makeTeachingCalendarRequest(date: date, cookie: cookie)
        let page = try await TimetablePageLoader().fetch(request, using: session)
        return try TeachingCalendarParser().parse(from: page.html, referenceDate: date)
    }
}
