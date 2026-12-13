import Foundation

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
    public let missingLists: [MissingList]
    public var isComplete: Bool { missingLists.isEmpty }
}

public enum ZhihuishuCourseError: Error, Equatable, Sendable {
    case directoryUnavailable, invalidList, timedOut
}

// Only the fields consumed by this reader cross the WebKit boundary.
struct ZHSListPage: Decodable, Sendable {
    struct Row: Decodable, Sendable {
        let id, name, course, recruit, start, end: String?
        let status, duration, closed, ended, late: Int?

        func directoryEntry(_ kind: ZhihuishuCourse.Kind) throws -> ZhihuishuCourse {
            guard let course, !course.isEmpty, course.utf8.allSatisfy({ (48...57).contains($0) }),
                  let name, !name.isEmpty else { throw ZhihuishuCourseError.invalidList }
            if kind == .shared {
                guard let recruit, !recruit.isEmpty, recruit.utf8.allSatisfy({ (48...57).contains($0) }) else {
                    throw ZhihuishuCourseError.invalidList
                }
            }
            return ZhihuishuCourse(kind: kind, name: name, courseID: course, recruitID: kind == .shared ? recruit : nil)
        }

        func task(in source: ZhihuishuCourse, kind: ZhihuishuCourseTask.Kind) throws -> ZhihuishuCourseTask? {
            guard let id, !id.isEmpty, let name, !name.isEmpty,
                  course == nil || course == source.courseID else { throw ZhihuishuCourseError.invalidList }
            if source.kind == .flipped {
                guard let status, (1...5).contains(status) else { throw ZhihuishuCourseError.invalidList }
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
            guard let date = formatter.date(from: value) else { throw ZhihuishuCourseError.invalidList }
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
    var missing: [ZhihuishuCourseTasks.MissingList] = []

    func result(now: Date = Date()) throws -> ZhihuishuCourseTasks {
        guard !courses.isEmpty || !missing.contains(.directory(.shared)) || !missing.contains(.directory(.flipped))
        else { throw ZhihuishuCourseError.directoryUnavailable }
        var seen = Set<String>()
        let locale = Locale(identifier: "zh_CN")
        let active = tasks.filter { !$0.isExpired(at: now) && seen.insert($0.id).inserted }.sorted {
            if $0.deadline != $1.deadline { return ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
            return $0.title.compare($1.title, options: [.numeric, .widthInsensitive], locale: locale) == .orderedAscending
        }
        return ZhihuishuCourseTasks(courses: courses, assignments: active.filter { $0.kind == .assignment },
                                    exams: active.filter { $0.kind == .exam }, missingLists: missing)
    }
}
