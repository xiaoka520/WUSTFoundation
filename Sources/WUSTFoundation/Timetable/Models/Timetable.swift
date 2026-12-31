/// 一个学期的全部上课安排。
public struct Timetable: Codable, Hashable, Sendable {
    /// 该记录所属的学期。
    public let term: AcademicTerm
    /// 课程的上课安排。
    public let meetings: [CourseMeeting]

    /// 将同一学期的上课安排组合成课表。
    public init(term: AcademicTerm, meetings: [CourseMeeting]) {
        self.term = term
        self.meetings = meetings
    }

    /// 按教学周筛选上课记录，保留同一天的多次上课安排。
    public func meetings(inWeek week: Int) -> [CourseMeeting] {
        return meetings.filter { meeting in
            meeting.weeks.contains(week)
        }
    }

    /// 按教学周和星期同时筛选上课记录。
    public func meetings(
        inWeek week: Int,
        on weekday: Weekday
    ) -> [CourseMeeting] {
        return meetings(inWeek: week).filter { meeting in
            meeting.weekday == weekday
        }
    }
}
