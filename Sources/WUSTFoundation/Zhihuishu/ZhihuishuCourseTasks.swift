import Foundation

public enum ZhihuishuListFailure: String, Error, Equatable, Sendable, LocalizedError {
    case http
    case rejected
    case structure
    case invalid
    case blockedNavigation
    case blockedService
    case blockedPassport
    case blockedReturn
    case unexpectedTab
    case noListPage
    case noListResponse
    case invalidCourse
    case invalidRecruit
    case invalidTask
    case courseMismatch
    case invalidStatus
    case invalidDate
    case missingID
    case missingCursor
    case repeatedCursor
    case noProgress
    case invalidTotal
    case timedOut
    case unavailable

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

public struct ZhihuishuCourse: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case shared, flipped }
    public let kind: Kind
    public let name: String
    public let courseID: String
    public let recruitID: String?
}

public struct ZhihuishuCourseTask: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case assignment, exam }
    public let id: String
    public let course: ZhihuishuCourse
    public let kind: Kind
    public let title: String
    public let startsAt: Date?
    public let deadline: Date?
    public let durationMinutes: Int?
    public let allowsLateSubmission: Bool

    public func isExpired(at date: Date = Date()) -> Bool {
        !allowsLateSubmission && (deadline.map { $0 <= date } ?? false)
    }
}

public struct ZhihuishuCourseTasks: Equatable, Sendable {
    public enum MissingList: Equatable, Sendable {
        case directory(ZhihuishuCourse.Kind)
        case tasks(ZhihuishuCourse, ZhihuishuCourseTask.Kind)
    }
    public let courses: [ZhihuishuCourse]
    public let assignments: [ZhihuishuCourseTask]
    public let exams: [ZhihuishuCourseTask]
    public struct ListIssue: Equatable, Sendable {
        public let list: MissingList
        public let reason: ZhihuishuListFailure
    }
    public let issues: [ListIssue]
    public var missingLists: [MissingList] { issues.map(\.list) }
    public var isComplete: Bool { issues.isEmpty }
}

public enum ZhihuishuCourseError: Error, Equatable, Sendable, LocalizedError {
    case directoryUnavailable, invalidList, timedOut
    case directoriesFailed(shared: ZhihuishuListFailure, flipped: ZhihuishuListFailure)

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

// Shared field normalization for the native directory and task endpoints.
struct ZHSListPage: Decodable, Sendable {
    static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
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
                guard let status, (1...5).contains(status) else { throw ZhihuishuListFailure.invalidStatus }
                guard status <= 2, closed != 1, kind != .exam || ended != 3 else { return nil }
            }
            // Shared records are read only from the official 未提交 tab.
            let key = [source.kind.rawValue, source.courseID, source.recruitID ?? "", kind.rawValue, id]
            return try ZhihuishuCourseTask(id: key.joined(separator: ":"), course: source, kind: kind, title: name,
                startsAt: Self.date(start), deadline: Self.date(end),
                durationMinutes: kind == .exam ? duration.flatMap { $0 > 0 ? $0 : nil } : nil,
                allowsLateSubmission: source.kind == .flipped && kind == .assignment && late == 1)
        }

        static func date(_ value: String?) throws -> Date? {
            guard let value, !value.isEmpty, value != "0" else { return nil }
            if let milliseconds = Int64(value), milliseconds > 0 {
                return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            guard let date = formatter.date(from: value) else { throw ZhihuishuListFailure.invalidDate }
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
        case let failure as ZhihuishuListFailure: failure
        case ZhihuishuCourseError.timedOut, URLError.timedOut: .timedOut
        case is DecodingError: .structure
        default: .unavailable
        }
        issues.append(.init(list: list, reason: reason))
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
