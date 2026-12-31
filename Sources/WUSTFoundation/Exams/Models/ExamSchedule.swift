import Foundation

/// 考试安排来自集中安排或自主申请表。
public enum ExamArrangementSource: String, Codable, Hashable, Sendable {
    /// 统一安排考试。
    case centralized
    /// 自主申请考试。
    case selfRequested

    /// 供界面展示的名称。
    public var name: String {
        switch self {
        case .centralized: return "统一安排考试"
        case .selfRequested: return "自主申请考试"
        }
    }
}

/// 考试表中的原始列名和值。
public struct ExamField: Codable, Hashable, Sendable {
    /// 供界面展示的名称。
    public let name: String
    /// 保留原始语义的字段值。
    public let value: String

    /// 保留考试表当前列的名称及未转换的单元格值。
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// 一场考试可解析的开始和结束时刻。
public struct ExamTimeRange: Codable, Hashable, Sendable {
    /// 该区间的起点。
    public let start: Date
    /// 该区间的结束位置。
    public let end: Date

    /// 将同一场考试的开始和结束时刻组成时间范围。
    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    /// 解释本地日期和时间时采用的时区标识。
    public var timeZoneIdentifier: String { "Asia/Shanghai" }
}

/// 一场考试的表格字段和可选时间范围。
public struct ExamArrangement: Codable, Hashable, Sendable {
    /// 该记录的数据来源。
    public let source: ExamArrangementSource
    /// 保留原字段名的业务数据。
    public let fields: [ExamField]
    /// 本次安排覆盖的时间区间。
    public let timeRange: ExamTimeRange?

    /// 指定考试安排来源和原始字段，时间无法确定时可省略范围。
    public init(source: ExamArrangementSource, fields: [ExamField], timeRange: ExamTimeRange?) {
        self.source = source
        self.fields = fields
        self.timeRange = timeRange
    }

    /// 教务系统的学期标识。
    public var termID: String { value(for: "学年学期") ?? "" }
    /// 课程在所属服务内的标识。
    public var courseID: String { value(for: "课程编号") ?? "" }
    /// 课程名称。
    public var courseName: String { value(for: "课程名称") ?? "" }
    /// 考试场次原文。
    public var examSession: String? { value(for: "考试场次") }
    /// 上课周次原文。
    public var weekText: String? { value(for: "周次") }
    /// 页面展示的星期原文。
    public var weekdayText: String? { value(for: "星期") }
    /// 源页面中节次的原文。
    public var sectionText: String? { value(for: "节次") }
    /// 页面展示的时间原文。
    public var timeText: String? { value(for: "时间") }
    /// 考试座位号。
    public var seatNumber: String? { value(for: "座位号") }
    /// 记录所对应的地点。
    public var location: String? { value(for: "场地") }
    /// 所属校区。
    public var campus: String? { value(for: "校区") }

    /// 按表头名称取出对应字段。缺少该字段时返回 nil。
    public func value(for fieldName: String) -> String? {
        fields.first { $0.name == fieldName }?.value
    }
}

/// 同一来源的考试表头和全部安排。
public struct ExamArrangementList: Codable, Hashable, Sendable {
    /// 该记录的数据来源。
    public let source: ExamArrangementSource
    /// 按源表顺序排列的列。
    public let columns: [String]
    /// 按原列表顺序排列的考试安排。
    public let arrangements: [ExamArrangement]

    /// 按同一来源的表头顺序保存考试记录。
    public init(source: ExamArrangementSource, columns: [String], arrangements: [ExamArrangement]) {
        self.source = source
        self.columns = columns
        self.arrangements = arrangements
    }
}

/// 本次查询对应的两类考试安排。
public struct ExamSchedule: Codable, Hashable, Sendable {
    /// 产生该结果的查询条件。
    public let query: ExamQuery
    /// 按来源分组的考试安排列表。
    public let lists: [ExamArrangementList]

    /// 将查询条件与返回的各来源考试列表关联。
    public init(query: ExamQuery, lists: [ExamArrangementList]) {
        self.query = query
        self.lists = lists
    }

    /// 按原列表顺序排列的考试安排。
    public var arrangements: [ExamArrangement] { lists.flatMap(\.arrangements) }
}
