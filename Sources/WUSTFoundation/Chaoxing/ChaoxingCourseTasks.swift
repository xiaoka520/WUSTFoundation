import Foundation
import SwiftSoup

// Swift's stable sort preserves source order for equal deadlines and titles.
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

public enum ChaoxingCourseError: String, Error, Equatable, Sendable, LocalizedError {
    case invalidLink
    case invalidCourseID
    case invalidClassID
    case invalidCPI
    case missingDirectory
    case missingHomework
    case missingParameters
    case invalidJSON
    case invalidStatus
    case invalidTasks
    case missingTitle
    case incompleteHomework
    case invalidPagination
    case requestFailed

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

public struct ChaoxingCourseTask: Sendable, Codable, Equatable {
    public enum Icon: String, Sendable, Codable, CaseIterable {
        case exam, homework, aiPractice
    }
    public let courseName: String
    public let title: String
    public let icon: Icon
    public let deadline: Date?
    /// The legacy work list supplies a rounded countdown, not an absolute timestamp.
    public let remainingText: String?

    public func isExpired(at date: Date = Date()) -> Bool {
        deadline.map { $0 <= date } ?? false
    }
}

public struct ChaoxingCourseTasks: Sendable, Equatable {
    public struct MissingList: Sendable, Equatable {
        public let courseName: String
        public let icon: ChaoxingCourseTask.Icon
        public let reason: ChaoxingCourseError
    }
    public let exams: [ChaoxingCourseTask]
    public let assignments: [ChaoxingCourseTask]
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
        // The cover links to the same class as the heading. Its overlay can
        // contain a status instead of the course name. Prefer headings before deduplication.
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
        // The pager uses a different path and rotates the form values on each page.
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
        let counts = progress.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard !rows.isEmpty() || html.contains("暂无作业") || counts == [0, 0] else {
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
        // xlPaging renders its links in JavaScript. Only read numeric metadata,
        // never navigate to a URL supplied by a script.
        func number(_ key: String) -> Int? {
            guard let range = html.range(of: key + #"\s*:\s*['"]?[0-9]+"#, options: .regularExpression) else { return nil }
            return Int(html[range].filter(\.isNumber))
        }
        let current = number("nowPage")
        let total = counts.count == 2 ? counts[1] : nil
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
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Row else { throw ChaoxingCourseError.invalidJSON }
        guard ["1", "true"].contains(ChaoxingInbox.string(root["status"]) ?? "") else {
            throw ChaoxingCourseError.invalidStatus
        }
        let ai = icon == .aiPractice
        let payload = ai ? (root["data"] as? Row)?["activeList"] : root["data"]
        guard let rows = payload as? [Row] else { throw ChaoxingCourseError.invalidTasks }
        return try rows.compactMap { row in
            func int(_ key: String) -> Int? { ChaoxingInbox.string(row[key]).flatMap(Int.init) }
            if ai {
                guard int("type") == 77, int("aiEvaluateAnswerStatus") != 2 else { return nil }
            } else {
                guard int("taskStatus") != 2, int("stuStatus") != 3,
                      !(int("stuStatus") == 4 && (int("evaluation") ?? 0) == 0) else { return nil }
            }
            let first = row["nameOne"] as? String ?? ""
            let title = ai ? (first.isEmpty ? row["nameFour"] as? String : first) : row["title"] as? String
            guard let title, !title.isEmpty else { throw ChaoxingCourseError.missingTitle }
            let end = int("endTime") ?? 0
            let deadline = end > 0 ? Date(timeIntervalSince1970: Double(end) / 1000) : nil
            return ChaoxingCourseTask(courseName: name, title: title, icon: icon,
                                      deadline: deadline, remainingText: nil)
        }
    }
}
