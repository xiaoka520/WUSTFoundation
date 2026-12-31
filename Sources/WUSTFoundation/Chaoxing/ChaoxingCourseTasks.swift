import Foundation
import SwiftSoup
protocol ChaoxingDatedItem {
    var deadline: Date? { get }
    var title: String { get }
}
extension ChaoxingCourseTask: ChaoxingDatedItem {}
extension ChaoxingAssignmentNotice: ChaoxingDatedItem {}
extension Sequence where Element: ChaoxingDatedItem {
    func sortedByDeadlineAndTitle() -> [Element] {
        let locale = Locale(identifier: "zh_CN")
        return sorted { lhs, rhs in
            switch (lhs.deadline, rhs.deadline) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                return lhs.title.compare(rhs.title, options: [.numeric, .widthInsensitive],
                                         locale: locale) == .orderedAscending
            }
        }
    }
}
/// 超星课程目录、课程身份或任务列表读取错误。
public enum ChaoxingCourseError: String, Error, Equatable, Sendable, LocalizedError {
    /// 超星课程入口地址无效。
    case invalidLink
    /// 超星课程编号缺失或无效。
    case invalidCourseID
    /// 超星班级编号缺失或无效。
    case invalidClassID
    /// 超星课程成员标识缺失或无效。
    case invalidCPI
    /// 未找到超星课程列表或空列表提示。
    case missingDirectory
    /// 未找到超星作业列表或空列表提示。
    case missingHomework
    /// 超星作业页面缺少查询参数。
    case missingParameters
    /// 超星任务响应无法解析为 JSON 对象。
    case invalidJSON
    /// 超星任务接口未返回成功状态。
    case invalidStatus
    /// 超星任务列表格式无效。
    case invalidTasks
    /// 超星任务缺少标题。
    case missingTitle
    /// 超星作业缺少标题或提交状态。
    case incompleteHomework
    /// 超星作业页码或条目数量与分页信息不一致。
    case invalidPagination
    /// 未能读取超星课程任务。
    case requestFailed
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidLink: "超星课程入口地址无效。"
        case .invalidCourseID: "超星课程编号缺失或无效。"
        case .invalidClassID: "超星班级编号缺失或无效。"
        case .invalidCPI: "超星课程成员标识缺失或无效。"
        case .missingDirectory: "未找到超星课程列表或空列表提示。"
        case .missingHomework: "未找到超星作业列表或空列表提示。"
        case .missingParameters: "超星作业页面缺少查询参数。"
        case .invalidJSON: "超星任务响应无法解析为 JSON 对象。"
        case .invalidStatus: "超星任务接口未返回成功状态。"
        case .invalidTasks: "超星任务列表格式无效。"
        case .missingTitle: "超星任务缺少标题。"
        case .incompleteHomework: "超星作业缺少标题或提交状态。"
        case .invalidPagination: "超星作业页码或条目数量与分页信息不一致。"
        case .requestFailed: "未能读取超星课程任务。"
        }
    }
}
/// 课程下的单项任务，保留展示类别和截止信息。
public struct ChaoxingCourseTask: Sendable, Codable, Equatable {
    /// 标识任务列表来源的图标类别。
    public enum Icon: String, Sendable, Codable, CaseIterable {
        /// 考试。
        case exam
        /// 课后作业。
        case homework
        /// 智能练习。
        case aiPractice
    }
    /// 课程名称。
    public let courseName: String
    /// 条目的展示标题。
    public let title: String
    /// 展示该项目时使用的图标。
    public let icon: Icon
    /// 服务给出的截止时间。
    public let deadline: Date?
    /// 服务展示的剩余时间原文。
    public let remainingText: String?
    /// 服务返回的任务状态。未识别的数值保留在这里，不能据此推断已完成。
    public internal(set) var taskStatus: Int? = nil
    /// 考试的学生状态或 AI 练习的作答状态。缺少状态时为 nil。
    public internal(set) var studentStatus: Int? = nil
    /// 判断截止时间是否已到，未提供截止时间时返回 false。
    public func isExpired(at date: Date = Date()) -> Bool {
        deadline.map { $0 <= date } ?? false
    }
}
/// 超星任务汇总，使用前检查是否有未读取的列表。
public struct ChaoxingCourseTasks: Sendable, Equatable {
    /// 未成功读取的课程任务列表及其来源。
    public struct MissingList: Sendable, Equatable {
        /// 课程名称。
        public let courseName: String
        /// 展示该项目时使用的图标。
        public let icon: ChaoxingCourseTask.Icon
        /// 导致当前结果的具体原因。
        public let reason: ChaoxingCourseError
        /// 列表解析失败时只保留结构字段，不包含任务标题、编号或响应值。
        public internal(set) var fieldPath: [String] = []
        /// 查询未完成时保留底层网络、业务或字段错误的脱敏分类。
        public internal(set) var failureReason: WUSTFailureReason? = nil
    }
    /// 本次读取到的考试。
    public let exams: [ChaoxingCourseTask]
    /// 作业列表，读取不完整时还需检查缺失项。
    public let assignments: [ChaoxingCourseTask]
    /// 未成功读取的任务列表，非空时结果不完整。
    public let missingLists: [MissingList]
    init(_ tasks: [ChaoxingCourseTask], missing: [MissingList], now: Date = Date()) {
        let active = tasks.filter { !$0.isExpired(at: now) }.sortedByDeadlineAndTitle()
        exams = active.filter { $0.icon == .exam }
        assignments = active.filter { $0.icon != .exam }
        missingLists = missing
    }
}
struct ChaoxingCourse {
    let name: String
    let course: String
    let clazz: String
    let cpi: String
    let entry: URL
    static func parse(_ html: String) throws -> [Self] {
        let doc = try SwiftSoup.parse(html)
        var seen = Set<String>()
        var courses: [Self] = []
        let selector = "a[href*=stucoursemiddle]"
        let titles = try doc.select("h3 " + selector).array()
        let fallback = try doc.select(selector).filter { $0.parent()?.tagName() != "h3" }
        for link in titles + fallback {
            let name = try link.select("h3").first()?.text() ?? link.text()
            guard !name.isEmpty, name != "课程已结束" else { continue }
            let href = try link.attr("href")
            guard let url = URL(string: href.hasPrefix("//") ? "https:" + href : href),
                  ChaoxingCourses.matches(url, base: ChaoxingCourses.middle) else {
                throw ChaoxingCourseError.invalidLink
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func field(_ key: String, _ failure: ChaoxingCourseError) throws -> String {
                guard let value = query.first(where: { $0.name.lowercased() == key })?.value,
                      !value.isEmpty, value.allSatisfy(\.isNumber) else { throw failure }
                return value
            }
            let course = try field("courseid", .invalidCourseID), clazz = try field("clazzid", .invalidClassID)
            if seen.insert(course + "-" + clazz).inserted {
                courses.append(try Self(name: name, course: course, clazz: clazz, cpi: field("cpi", .invalidCPI), entry: url))
            }
        }
        guard !courses.isEmpty || html.contains("暂无课程") else { throw ChaoxingCourseError.missingDirectory }
        return courses
    }
    struct HomeworkPage {
        let tasks: [ChaoxingCourseTask]
        let issue: ChaoxingCourseError?
        let rows: Int
        let total: Int?
        let number: Int?
        let pages: Int?
        let next: URL?
    }
    private func nextPage(_ doc: Document, number: Int?, pages: Int?) throws -> URL? {
        guard let number, let pages, number > 0, number < pages else { return nil }
        var link = URLComponents(string: ChaoxingCourses.one + "/mooc-ans/mooc2/work/list")!
        var items: [URLQueryItem] = []
        for key in ["courseId", "classId", "cpi", "enc", "status", "pageNum", "topicId"] {
            if key == "pageNum" {
                items.append(.init(name: key, value: String(number + 1)))
                continue
            }
            guard let input = try doc.select("input#\(key)").first() else { return nil }
            let value = try input.val()
            switch key {
            case "courseId" where value != course, "classId" where value != clazz,
                 "cpi" where value != cpi, "enc" where value.isEmpty: return nil
            default: items.append(.init(name: key, value: value))
            }
        }
        link.queryItems = items
        return link.url
    }
    func homework(_ html: String, reference: Date) throws -> HomeworkPage {
        let doc = try SwiftSoup.parse(html)
        let rows = try doc.select(".bottomList li")
        let progress = try doc.select(".work-progress-box span").last()?.text() ?? ""
        let counts = progress.split(separator: "/", omittingEmptySubsequences: false)
        let total: Int?
        if progress.isEmpty {
            total = nil
        } else {
            guard counts.count == 2, let done = Int(counts[0].trimmingCharacters(in: .whitespaces)),
                  let all = Int(counts[1].trimmingCharacters(in: .whitespaces)), done >= 0, done <= all else {
                throw ChaoxingCourseError.invalidPagination
            }
            total = all
        }
        guard !rows.isEmpty() || html.contains("暂无作业") || total == 0 else {
            throw ChaoxingCourseError.missingHomework
        }
        var issue: ChaoxingCourseError?
        var tasks: [ChaoxingCourseTask] = []
        for row in rows {
            guard try row.select(".icon-zy").first() != nil else { continue }
            let state = try row.select(".status").text()
            let time = try row.select(".time").text()
            guard !["已完成", "已交", "已批阅", "待批阅", "已提交", "已过期"].contains(state),
                  !time.contains("已截止"), !time.contains("已结束"), !time.contains("已过期") else { continue }
            let title = try row.select(".right-content p.overHidden2").text()
            guard !title.isEmpty, !state.isEmpty else {
                issue = .incompleteHomework
                continue
            }
            let remaining = time.contains("剩余") ? time : nil
            let deadline = remaining.flatMap { Self.countdown($0, reference: reference) }
            tasks.append(ChaoxingCourseTask(courseName: name, title: title, icon: .homework,
                                            deadline: deadline, remainingText: remaining))
        }
        func number(_ key: String) -> Int? {
            guard let range = html.range(of: key + #"\s*:\s*['"]?[0-9]+"#, options: .regularExpression) else { return nil }
            return Int(html[range].filter(\.isNumber))
        }
        let current = number("nowPage")
        let pages = number("pageNum")
        if pages == nil, let total, total > rows.size() { issue = .invalidPagination }
        return try HomeworkPage(tasks: tasks, issue: issue, rows: rows.size(), total: total,
                                number: current, pages: pages,
                                next: nextPage(doc, number: current, pages: pages))
    }
    static func countdown(_ text: String, reference: Date) -> Date? {
        var seconds = 0.0
        for (unit, multiplier) in [("天", 86400.0), ("小时", 3600), ("分钟", 60), ("秒", 1)] {
            if let range = text.range(of: "[0-9]+(?=\\s*" + unit + ")", options: .regularExpression),
               let value = Double(text[range]) {
                seconds += value * multiplier
            }
        }
        guard seconds > 0 else { return text.contains("剩余0分钟") ? reference : nil }
        return reference.addingTimeInterval(seconds)
    }
    func tasks(_ data: Data, icon: ChaoxingCourseTask.Icon) throws -> [ChaoxingCourseTask] {
        typealias Row = [String: Any]
        let op = WUSTOperation.inbox
        let root = try op.object(data)
        guard let success = JSONScalar.flag(root["status"]) else {
            throw op.badField(root["status"], "status", expected: String.self)
        }
        guard success else { throw ChaoxingCourseError.invalidStatus }
        let ai = icon == .aiPractice
        let rows = try op.required(root, ai ? "data.activeList" : "data", as: [Row].self)
        return try rows.compactMap { row in
            func int(_ key: String, _ path: StaticString) throws -> Int? {
                guard let raw = row[key], !(raw is NSNull) else { return nil }
                guard let integer = JSONScalar.integer(raw) else {
                    throw WUSTOperation.inbox.badField(raw, path, expected: String.self)
                }
                return integer
            }
            let taskStatus: Int?, studentStatus: Int?
            if ai {
                guard let type = try int("type", "data.activeList.type") else {
                    throw WUSTOperation.inbox.badField(row["type"], "data.activeList.type", expected: Int.self)
                }
                guard type == 77 else { return nil }
                taskStatus = nil
                studentStatus = try int("aiEvaluateAnswerStatus", "data.activeList.aiEvaluateAnswerStatus")
                guard studentStatus != 2 else { return nil }
            } else {
                taskStatus = try int("taskStatus", "data.taskStatus")
                studentStatus = try int("stuStatus", "data.stuStatus")
                guard taskStatus != 2, studentStatus != 3 else { return nil }
                if studentStatus == 4 {
                    guard let evaluation = try int("evaluation", "data.evaluation") else {
                        throw WUSTOperation.inbox.badField(row["evaluation"], "data.evaluation", expected: Int.self)
                    }
                    if evaluation == 0 { return nil }
                }
            }
            let key: String
            let path: StaticString
            if ai {
                let primary = row["nameOne"]
                if primary == nil || primary is NSNull || (primary as? String) == "" {
                    key = "nameFour"
                    path = "data.activeList.nameFour"
                } else {
                    key = "nameOne"
                    path = "data.activeList.nameOne"
                }
            } else {
                key = "title"
                path = "data.title"
            }
            guard let title = row[key] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw op.badField(row[key], path, expected: String.self)
            }
            let deadline: Date?
            if let raw = row["endTime"], !(raw is NSNull) {
                guard let text = (raw as? String) ?? JSONScalar.integer(raw).map(String.init) else {
                    throw op.issue(.type, "data.endTime", actualField: .observed(raw))
                }
                if text == "0" { deadline = nil }
                else if let date = JSONScalar.taskDate(text) { deadline = date }
                else { throw op.issue(.format, "data.endTime", actualField: .observed(raw)) }
            } else { deadline = nil }
            return ChaoxingCourseTask(courseName: name, title: title, icon: icon,
                                      deadline: deadline, remainingText: nil,
                                      taskStatus: taskStatus, studentStatus: studentStatus)
        }
    }
}
