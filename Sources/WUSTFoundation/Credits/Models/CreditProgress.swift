import Foundation

/// 学分分类、通识选修、学期统计和课程明细的汇总。
public struct CreditProgress: Codable, Hashable, Sendable {
    /// 按课程分类汇总的学分进度。
    public let courseCategories: [CreditCategoryProgress]
    /// 通识选修各项学分进度。
    public let generalElectives: [CreditCategoryProgress]
    /// 以往学期的统计结果。
    public let pastSemesterStatistics: CreditSemesterStatistics?
    /// 本次查询返回的课程。
    public let courses: [CreditCourseProgress]
}

/// 一项课程分类的要求学分和已获得学分，空值与零学分分别保留。
public struct CreditCategoryProgress: Codable, Hashable, Sendable {
    /// 供界面展示的名称。
    public let name: String
    /// 课程属性原文。
    public let courseAttribute: String?
    /// 培养要求规定的学分。
    public let requiredCredits: Decimal?
    /// 已取得的学分。
    public let earnedCredits: Decimal?

    /// 距离满足要求仍需取得的学分。
    public var remainingCredits: Decimal? {
        guard let requiredCredits, let earnedCredits else { return nil }
        return max(0, requiredCredits - earnedCredits)
    }
}

/// 教务系统返回的历学期课程数量和学分统计。
public struct CreditSemesterStatistics: Codable, Hashable, Sendable {
    /// 纳入统计的学期数。
    public let semesterCount: Int?
    /// 已完成的课程数。
    public let completedCourseCount: Int?
    /// 已完成的学分。
    public let completedCredits: Decimal?
    /// 每学期平均学分。
    public let averageCreditsPerSemester: Decimal?
    /// 未通过的课程数。
    public let failedCourseCount: Int?
    /// 未通过课程对应的学分。
    public let failedCredits: Decimal?
    /// 尚未选修的课程数。
    public let unselectedCourseCount: Int?
    /// 尚未选修的课程学分。
    public let unselectedCredits: Decimal?
    /// 要求修读但没有学分的课程数。
    public let requiredCourseCountWithoutCredits: Int?
    /// 尚未取得的要求学分。
    public let requiredCreditsNotEarned: Decimal?
}

/// 单门课程的学期、课程标识、学分和修读状态。
public struct CreditCourseProgress: Codable, Hashable, Sendable {
    /// 教务系统的学期标识。
    public let termID: String?
    /// 课程在所属服务内的标识。
    public let courseID: String
    /// 课程名称。
    public let courseName: String
    /// 教务记录中的学分。
    public let credits: Decimal?
    /// 教务系统标注的课程性质。
    public let courseNature: String?
    /// 课程属性原文。
    public let courseAttribute: String?
    /// 服务返回的状态原值。
    public let status: String?
}
