/// 成绩表中按原始列名保存的一个值。
public struct GradeField: Codable, Hashable, Sendable {
    /// 供界面展示的名称。
    public let name: String
    /// 保留原始语义的字段值。
    public let value: String

    /// 保存原始列名与文本，允许非数值成绩。
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// 单条课程成绩，保留原始字段和非数值成绩文本。
public struct GradeRecord: Codable, Hashable, Sendable {
    /// 保留原字段名的业务数据。
    public let fields: [GradeField]

    /// 按原表列顺序组合一条课程记录。
    public init(fields: [GradeField]) {
        self.fields = fields
    }

    /// 教务系统的学期标识。
    public var termID: String { value(for: "开课学期") ?? "" }
    /// 课程在所属服务内的标识。
    public var courseID: String { value(for: "课程编号") ?? "" }
    /// 课程名称。
    public var courseName: String { value(for: "课程名称") ?? "" }
    /// 服务记录的成绩。
    public var score: String { value(for: "成绩") ?? "" }
    /// 所属分组名称。
    public var groupName: String? { value(for: "分组名") }
    /// 成绩的附加标记。
    public var scoreFlag: String? { value(for: "成绩标识") }
    /// 教务记录中的学分。
    public var credits: String? { value(for: "学分") }
    /// 课程总学时原文。
    public var totalHours: String? { value(for: "总学时") }
    /// 该条成绩对应的绩点。
    public var gradePoint: String? { value(for: "绩点") }
    /// 重修记录对应的学期标识。
    public var retakeTermID: String? { value(for: "补重学期") }
    /// 教务系统登记的考核方式。
    public var assessmentMethod: String? { value(for: "考核方式") }
    /// 考试类型。
    public var examType: String? { value(for: "考试性质") }
    /// 教务系统标注的课程性质。
    public var courseNature: String? { value(for: "课程性质") }
    /// 通识选修课的分类信息。
    public var generalElectiveCategory: String? { value(for: "通选课类别") }

    /// 按表头名称取得原始字段文本。缺失字段与空字符串可分别处理。
    public func value(for fieldName: String) -> String? {
        fields.first { $0.name == fieldName }?.value
    }
}

/// 一次成绩查询的筛选条件、列名和记录。
public struct GradeReport: Codable, Hashable, Sendable {
    /// 产生该结果的查询条件。
    public let query: GradeQuery
    /// 按源表顺序排列的列。
    public let columns: [String]
    /// 本页的业务记录。
    public let records: [GradeRecord]

    /// 将成绩记录、原始表头与本次筛选条件关联。
    public init(query: GradeQuery, columns: [String], records: [GradeRecord]) {
        self.query = query
        self.columns = columns
        self.records = records
    }
}
