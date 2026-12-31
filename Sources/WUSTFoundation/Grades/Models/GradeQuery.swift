/// 查询全部成绩或只查看最佳成绩的显示选项。
public enum GradeDisplayMode: String, Codable, Hashable, Sendable {
    /// 返回全部符合条件的成绩。
    case all = "all"
    /// 仅返回最佳成绩。
    case best = "max"
}

/// 成绩查询的学期、课程、显示模式和重修选项。
public struct GradeQuery: Codable, Hashable, Sendable {
    /// 教务系统的学期标识。
    public let termID: String?
    /// 成绩筛选使用的课程性质标识。
    public let courseNatureID: String?
    /// 课程名称。
    public let courseName: String
    /// 成绩列表的显示方式。
    public let displayMode: GradeDisplayMode
    /// 查询是否包括重修记录。
    public let includesRetakes: Bool

    /// 组合学期、课程性质、课程名和显示模式，按需包含重修记录。
    public init(
        termID: String? = nil,
        courseNatureID: String? = nil,
        courseName: String = "",
        displayMode: GradeDisplayMode = .all,
        includesRetakes: Bool = false
    ) {
        self.termID = termID
        self.courseNatureID = courseNatureID
        self.courseName = courseName
        self.displayMode = displayMode
        self.includesRetakes = includesRetakes
    }
}

/// 成绩表单选项的提交标识及显示名称。
public struct GradeOption: Codable, Hashable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 供界面展示的名称。
    public let name: String

    /// 保留提交表单使用的标识和展示名称。
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// 服务端允许使用的学期、课程性质和成绩显示模式。
public struct GradeQueryOptions: Codable, Hashable, Sendable {
    /// 当前页面可选的学期。
    public let terms: [GradeOption]
    /// 可用于筛选成绩的课程性质。
    public let courseNatures: [GradeOption]
    /// 可用于查询的成绩显示方式。
    public let displayModes: [GradeOption]

    /// 组合成绩查询页提供的学期、课程性质和显示方式。
    public init(terms: [GradeOption], courseNatures: [GradeOption], displayModes: [GradeOption]) {
        self.terms = terms
        self.courseNatures = courseNatures
        self.displayModes = displayModes
    }
}
