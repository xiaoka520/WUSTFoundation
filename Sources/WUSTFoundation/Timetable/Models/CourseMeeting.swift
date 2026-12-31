/// 教学星期，星期一为一周的第一天。
public enum Weekday: Int, Codable, Hashable, Sendable {
    /// 星期一。
    case monday = 1
    /// 星期二。
    case tuesday = 2
    /// 星期三。
    case wednesday = 3
    /// 星期四。
    case thursday = 4
    /// 星期五。
    case friday = 5
    /// 星期六。
    case saturday = 6
    /// 星期日。
    case sunday = 7
}

/// 一门课程在指定星期、周次和节次的上课安排。
public struct CourseMeeting: Codable, Hashable, Sendable {
    /// 课程在所属服务内的标识。
    public let courseID: String?
    /// 供界面展示的名称。
    public let name: String
    /// 授课教师。
    public let teacher: String?
    /// 课程对应的教学班。
    public let teachingClass: String?
    /// 记录所对应的地点。
    public let location: String?
    /// 所属星期。
    public let weekday: Weekday
    /// 课程安排包含的教学周。
    public let weeks: [Int]
    /// 上课节次。
    public let sections: [Int]

    /// 将课程信息与指定的星期、周次和节次关联。
    public init(
        name: String,
        weekday: Weekday,
        weeks: [Int],
        sections: [Int],
        courseID: String? = nil,
        teacher: String? = nil,
        teachingClass: String? = nil,
        location: String? = nil
    ) {
        self.name = name
        self.weekday = weekday
        self.weeks = weeks
        self.sections = sections
        self.courseID = courseID
        self.teacher = teacher
        self.teachingClass = teachingClass
        self.location = location
    }
}
