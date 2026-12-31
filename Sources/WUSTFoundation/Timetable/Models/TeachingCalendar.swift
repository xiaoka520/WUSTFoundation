import Foundation

/// 教学周序号及对应的起止日期。
public struct TeachingWeek: Codable, Hashable, Sendable {
    /// 学期内的教学周序号。
    public let number: Int
    /// 本教学周开始的校园日期。
    public let startDate: AcademicDate
    /// 本教学周结束的校园日期。
    public let endDate: AcademicDate
}

/// 以参考日期和周序为基准的教学日历。
public struct TeachingCalendar: Codable, Hashable, Sendable {
    /// 用于推算教学周的基准日期。
    public let referenceDate: AcademicDate
    /// 基准日期所在的教学周。
    public let referenceWeek: Int
    /// 本学期教学周总数。
    public let totalWeeks: Int
    /// 校历第一周的星期一。
    public let firstMonday: AcademicDate
    /// 校历最后一周的星期日。
    public let lastSunday: AcademicDate

    /// 使用参考日期、该日所在教学周和总周数建立校历。
    public init(referenceDate: AcademicDate, referenceWeek: Int, totalWeeks: Int) throws {
        guard referenceWeek >= 1, totalWeeks >= referenceWeek else {
            throw TimetableError.invalidTeachingWeek
        }
        let (offset, offsetOverflow) = (referenceWeek - 1).multipliedReportingOverflow(by: 7)
        let (length, lengthOverflow) = totalWeeks.multipliedReportingOverflow(by: 7)
        guard !offsetOverflow, !lengthOverflow else {
            throw TimetableError.invalidTeachingWeek
        }
        let weekday = try referenceDate.weekday()
        let referenceMonday = try referenceDate.adding(days: -(weekday.rawValue - 1))
        let firstMonday = try referenceMonday.adding(days: -offset)
        let lastSunday = try firstMonday.adding(days: length - 1)
        self.referenceDate = referenceDate
        self.referenceWeek = referenceWeek
        self.totalWeeks = totalWeeks
        self.firstMonday = firstMonday
        self.lastSunday = lastSunday
    }

    /// 取得指定教学周的起止日期，教学周从 1 开始。
    public func range(ofWeek week: Int) throws -> TeachingWeek {
        guard week >= 1, week <= totalWeeks else {
            throw TimetableError.invalidTeachingWeek
        }
        let (offset, overflow) = (week - 1).multipliedReportingOverflow(by: 7)
        guard !overflow else { throw TimetableError.invalidTeachingWeek }
        let startDate = try firstMonday.adding(days: offset)
        return TeachingWeek(number: week, startDate: startDate, endDate: try startDate.adding(days: 6))
    }

    /// 查找日期所属的教学周，日期超出本学期范围时返回 nil。
    public func week(containing date: AcademicDate) throws -> Int? {
        guard date >= firstMonday, date <= lastSunday else { return nil }
        return try date.days(since: firstMonday) / 7 + 1
    }

    /// 根据教学周与星期计算对应的校园日期。
    public func date(inWeek week: Int, on weekday: Weekday) throws -> AcademicDate {
        try range(ofWeek: week).startDate.adding(days: weekday.rawValue - 1)
    }

    private enum CodingKeys: String, CodingKey {
        case referenceDate, referenceWeek, totalWeeks, firstMonday, lastSunday
    }

    /// 解码并核对教学周与参考日期，拒绝无效周序。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            referenceDate: container.decode(AcademicDate.self, forKey: .referenceDate),
            referenceWeek: container.decode(Int.self, forKey: .referenceWeek),
            totalWeeks: container.decode(Int.self, forKey: .totalWeeks)
        )
    }
}
