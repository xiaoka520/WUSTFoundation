import Foundation
/// 智慧树单个目录或任务列表读取失败的具体原因。
public enum ZhihuishuListFailure: String, Error, Equatable, Sendable, LocalizedError {
    /// 智慧树列表请求未成功。
    case http
    /// 智慧树拒绝了列表查询。
    case rejected
    /// 智慧树列表结构无法识别。
    case structure
    /// 智慧树列表响应无效。
    case invalid
    /// 智慧树页面跳转地址不受支持。
    case blockedNavigation
    /// 智慧树考试服务地址不受支持。
    case blockedService
    /// 智慧树登录跳转地址不受支持。
    case blockedPassport
    /// 智慧树登录回跳地址不匹配。
    case blockedReturn
    /// 智慧树未打开待提交选项卡。
    case unexpectedTab
    /// 未能打开智慧树任务页面。
    case noListPage
    /// 未收到智慧树任务列表响应。
    case noListResponse
    /// 智慧树课程编号或名称无效。
    case invalidCourse
    /// 智慧树共享课批次编号无效。
    case invalidRecruit
    /// 智慧树任务编号或名称缺失。
    case invalidTask
    /// 智慧树任务所属课程与查询不一致。
    case courseMismatch
    /// 智慧树任务状态缺失或不受支持。
    case invalidStatus
    /// 智慧树任务时间格式无效。
    case invalidDate
    /// 智慧树列表条目缺少标识。
    case missingID
    /// 智慧树未返回下一页标识。
    case missingCursor
    /// 智慧树下一页标识重复。
    case repeatedCursor
    /// 智慧树翻页后未返回新条目。
    case noProgress
    /// 智慧树列表总数缺失或前后不一致。
    case invalidTotal
    /// 等待智慧树列表超时。
    case timedOut
    /// 未能读取智慧树列表。
    case unavailable
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .http: "智慧树列表请求未成功。"
        case .rejected: "智慧树拒绝了列表查询。"
        case .structure: "智慧树列表结构无法识别。"
        case .invalid: "智慧树列表响应无效。"
        case .blockedNavigation: "智慧树页面跳转地址不受支持。"
        case .blockedService: "智慧树考试服务地址不受支持。"
        case .blockedPassport: "智慧树登录跳转地址不受支持。"
        case .blockedReturn: "智慧树登录回跳地址不匹配。"
        case .unexpectedTab: "智慧树未打开待提交选项卡。"
        case .noListPage: "未能打开智慧树任务页面。"
        case .noListResponse: "未收到智慧树任务列表响应。"
        case .invalidCourse: "智慧树课程编号或名称无效。"
        case .invalidRecruit: "智慧树共享课批次编号无效。"
        case .invalidTask: "智慧树任务编号或名称缺失。"
        case .courseMismatch: "智慧树任务所属课程与查询不一致。"
        case .invalidStatus: "智慧树任务状态缺失或不受支持。"
        case .invalidDate: "智慧树任务时间格式无效。"
        case .missingID: "智慧树列表条目缺少标识。"
        case .missingCursor: "智慧树未返回下一页标识。"
        case .repeatedCursor: "智慧树下一页标识重复。"
        case .noProgress: "智慧树翻页后未返回新条目。"
        case .invalidTotal: "智慧树列表总数缺失或前后不一致。"
        case .timedOut: "等待智慧树列表超时。"
        case .unavailable: "未能读取智慧树列表。"
        }
    }
}
/// 共享课或翻转课的课程标识、名称和选课信息。
public struct ZhihuishuCourse: Codable, Hashable, Sendable {
    /// 课程或任务的所属类别。
    public enum Kind: String, Codable, Sendable {
        /// 共享课程。
        case shared
        /// 翻转课堂。
        case flipped
    }
    /// 当前记录所属的业务类型。
    public let kind: Kind
    /// 供界面展示的名称。
    public let name: String
    /// 课程在所属服务内的标识。
    public let courseID: String
    /// 课程所属招生批次的标识。
    public let recruitID: String?
}
/// 按课程区分的作业或考试安排，包含截止时间。
public struct ZhihuishuCourseTask: Codable, Equatable, Sendable, Identifiable {
    /// 课程或任务的所属类别。
    public enum Kind: String, Codable, Sendable {
        /// 课程作业。
        case assignment
        /// 考试。
        case exam
    }
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 该记录所属的课程。
    public let course: ZhihuishuCourse
    /// 当前记录所属的业务类型。
    public let kind: Kind
    /// 条目的展示标题。
    public let title: String
    /// 任务开始时刻。
    public let startsAt: Date?
    /// 服务给出的截止时间。
    public let deadline: Date?
    /// 持续时间，单位为分钟。
    public let durationMinutes: Int?
    /// 任务截止后是否仍允许提交。
    public let allowsLateSubmission: Bool
    /// 判断截止时间是否已到，未提供截止时间时返回 false。
    public func isExpired(at date: Date = Date()) -> Bool {
        !allowsLateSubmission && (deadline.map { $0 <= date } ?? false)
    }
}
/// 课程和任务汇总，缺失列表与失败原因另行保留。
public struct ZhihuishuCourseTasks: Equatable, Sendable {
    /// 未成功读取的课程任务列表及其来源。
    public enum MissingList: Equatable, Sendable {
        /// 指定课程类别的目录。
        case directory(ZhihuishuCourse.Kind)
        /// 指定课程与任务类别下的列表。
        case tasks(ZhihuishuCourse, ZhihuishuCourseTask.Kind)
    }
    /// 本次查询返回的课程。
    public let courses: [ZhihuishuCourse]
    /// 作业列表，读取不完整时还需检查缺失项。
    public let assignments: [ZhihuishuCourseTask]
    /// 本次读取到的考试。
    public let exams: [ZhihuishuCourseTask]
    /// 具体缺失的课程列表及其读取失败原因。
    public struct ListIssue: Equatable, Sendable {
        /// 未能完成读取的列表类别。
        public let list: MissingList
        /// 导致当前结果的具体原因。
        public let reason: ZhihuishuListFailure
        /// 新增且尚未定义的任务状态。此时列表不完整，不能推断任务已完成。
        public internal(set) var unrecognizedTaskStatus: Int? = nil
    }
    /// 本次读取发现的问题。
    public let issues: [ListIssue]
    /// 未成功读取的任务列表，非空时结果不完整。
    public var missingLists: [MissingList] { issues.map(\.list) }
    /// 本次结果是否完整。
    public var isComplete: Bool { issues.isEmpty }
}
/// 课程目录不可用或整体任务查询失败。
public enum ZhihuishuCourseError: Error, Equatable, Sendable, LocalizedError {
    /// 智慧树共享课和翻转课目录均未能读取。
    case directoryUnavailable
    /// 智慧树课程或任务列表格式无效。
    case invalidList
    /// 等待智慧树列表超时。
    case timedOut
    /// 课程目录读取失败。
    case directoriesFailed(shared: ZhihuishuListFailure, flipped: ZhihuishuListFailure)
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .directoriesFailed(let shared, let flipped):
            "共享课目录读取失败，\(shared.localizedDescription)翻转课目录读取失败，\(flipped.localizedDescription)"
        case .directoryUnavailable: "智慧树共享课和翻转课目录均未能读取。"
        case .invalidList: "智慧树课程或任务列表格式无效。"
        case .timedOut: "等待智慧树课程列表响应超时。"
        }
    }
}
struct UnrecognizedZHSStatus: Error { let value: Int }

struct ZHSListPage: Decodable, Sendable {
    static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }
    static func optionalText(_ value: Any?, failure: ZhihuishuListFailure) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let text = string(value) else { throw failure }
        return text
    }
    static func optionalInteger(_ value: Any?, flag: Bool = false) throws -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if flag, let boolean = JSONScalar.flag(value) { return boolean ? 1 : 0 }
        guard let number = JSONScalar.integer(value) else { throw ZhihuishuListFailure.invalidStatus }
        return number
    }
    struct Row: Decodable, Sendable {
        let id, name, course, recruit, start, end: String?
        let status, duration, closed, ended, late: Int?
        func directoryEntry(_ kind: ZhihuishuCourse.Kind) throws -> ZhihuishuCourse {
            guard let course, !course.isEmpty, course.utf8.allSatisfy({ (48...57).contains($0) }),
                  let name, !name.isEmpty else { throw ZhihuishuListFailure.invalidCourse }
            if kind == .shared {
                guard let recruit, !recruit.isEmpty, recruit.utf8.allSatisfy({ (48...57).contains($0) }) else {
                    throw ZhihuishuListFailure.invalidRecruit
                }
            }
            return ZhihuishuCourse(kind: kind, name: name, courseID: course, recruitID: kind == .shared ? recruit : nil)
        }
        func task(in source: ZhihuishuCourse, kind: ZhihuishuCourseTask.Kind) throws -> ZhihuishuCourseTask? {
            guard let id, !id.isEmpty, let name, !name.isEmpty else { throw ZhihuishuListFailure.invalidTask }
            guard course == nil || course == source.courseID else { throw ZhihuishuListFailure.courseMismatch }
            if source.kind == .flipped {
                guard let status else { throw ZhihuishuListFailure.invalidStatus }
                guard (1...5).contains(status) else { throw UnrecognizedZHSStatus(value: status) }
                guard status <= 2, closed != 1, kind != .exam || ended != 3 else { return nil }
            }
            let key = [source.kind.rawValue, source.courseID, source.recruitID ?? "", kind.rawValue, id]
            return try ZhihuishuCourseTask(id: key.joined(separator: ":"), course: source, kind: kind, title: name,
                startsAt: Self.date(start), deadline: Self.date(end),
                durationMinutes: kind == .exam ? duration.flatMap { $0 > 0 ? $0 : nil } : nil,
                allowsLateSubmission: source.kind == .flipped && kind == .assignment && late == 1)
        }
        static func date(_ value: String?) throws -> Date? {
            guard let value, !value.isEmpty, value != "0" else { return nil }
            guard let date = JSONScalar.taskDate(value) else { throw ZhihuishuListFailure.invalidDate }
            return date
        }
    }
    let rows: [Row]
    let total: Int?
    let next: Int?
}
struct ZHSTaskCollection {
    var courses: [ZhihuishuCourse] = []
    var tasks: [ZhihuishuCourseTask] = []
    var issues: [ZhihuishuCourseTasks.ListIssue] = []
    mutating func record(_ list: ZhihuishuCourseTasks.MissingList, _ error: Error) {
        let reason: ZhihuishuListFailure = switch error {
        case is UnrecognizedZHSStatus: .invalidStatus
        case let failure as ZhihuishuListFailure: failure
        case ZhihuishuCourseError.timedOut, URLError.timedOut: .timedOut
        case is DecodingError: .structure
        default: .unavailable
        }
        issues.append(.init(list: list, reason: reason, unrecognizedTaskStatus: (error as? UnrecognizedZHSStatus)?.value))
    }
    func result(now: Date = Date()) throws -> ZhihuishuCourseTasks {
        if courses.isEmpty,
           let shared = issues.first(where: { $0.list == .directory(.shared) }),
           let flipped = issues.first(where: { $0.list == .directory(.flipped) }) {
            throw ZhihuishuCourseError.directoriesFailed(shared: shared.reason, flipped: flipped.reason)
        }
        var seen = Set<String>()
        let locale = Locale(identifier: "zh_CN")
        let active = tasks.filter { !$0.isExpired(at: now) && seen.insert($0.id).inserted }.sorted {
            if $0.deadline != $1.deadline { return ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
            return $0.title.compare($1.title, options: [.numeric, .widthInsensitive], locale: locale) == .orderedAscending
        }
        return ZhihuishuCourseTasks(courses: courses, assignments: active.filter { $0.kind == .assignment },
                                    exams: active.filter { $0.kind == .exam }, issues: issues)
    }
}
