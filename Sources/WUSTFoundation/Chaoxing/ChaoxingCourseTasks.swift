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
        for link in try doc.select("a[href*=stucoursemiddle]") {
            let name = try link.text()
            guard !name.isEmpty else { continue }
            let href = try link.attr("href")
            guard let url = URL(string: href.hasPrefix("//") ? "https:" + href : href),
                  ChaoxingCourses.matches(url, base: ChaoxingCourses.middle) else {
                throw ChaoxingInboxError.invalidResponse
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func field(_ key: String) throws -> String {
                guard let value = query.first(where: { $0.name.lowercased() == key })?.value,
                      !value.isEmpty, value.allSatisfy(\.isNumber) else { throw ChaoxingInboxError.invalidResponse }
                return value
            }
            let course = try field("courseid"), clazz = try field("clazzid")
            if seen.insert(course + "-" + clazz).inserted {
                courses.append(try Self(name: name, course: course, clazz: clazz, cpi: field("cpi"), entry: url))
            }
        }
        guard !courses.isEmpty || html.contains("暂无课程") else { throw ChaoxingInboxError.invalidResponse }
        return courses
    }

    struct HomeworkPage {
        let tasks: [ChaoxingCourseTask]
        let incomplete: Bool
        let rows: Int
        let total: Int?
        let number: Int?
        let pages: Int?
        let status: String?
        let topic: String?

        func url(after base: URL, page: Int) throws -> URL {
            guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
                throw ChaoxingInboxError.invalidResponse
            }
            var items = components.queryItems ?? []
            if let status { items.append(.init(name: "status", value: status)) }
            items.append(.init(name: "pageNum", value: String(page)))
            if let topic { items.append(.init(name: "topicId", value: topic)) }
            components.queryItems = items
            guard let url = components.url else { throw ChaoxingInboxError.invalidResponse }
            return url
        }
    }

    func homework(_ html: String, reference: Date) throws -> HomeworkPage {
        let doc = try SwiftSoup.parse(html)
        let rows = try doc.select(".bottomList li")
        let progress = try doc.select(".work-progress-box span").last()?.text() ?? ""
        let counts = progress.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard !rows.isEmpty() || html.contains("暂无作业") || counts == [0, 0] else {
            throw ChaoxingInboxError.invalidResponse
        }
        var incomplete = false
        var tasks: [ChaoxingCourseTask] = []
        for row in rows {
            guard try row.select(".icon-zy").first() != nil else { continue }
            let state = try row.select(".status").text()
            let time = try row.select(".time").text()
            guard !["已完成", "已交", "已批阅", "待批阅", "已提交", "已过期"].contains(state),
                  !time.contains("已截止"), !time.contains("已结束"), !time.contains("已过期") else { continue }
            let title = try row.select(".right-content p.overHidden2").text()
            guard !title.isEmpty, !state.isEmpty else {
                incomplete = true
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
        func parameter(_ key: String) throws -> String? {
            if let input = try doc.select("input#\(key), input[name=\(key)]").first() {
                return try input.val()
            }
            guard let range = html.range(of: #"\b"# + key + #"\s*=\s*['"]?-?[0-9]+"#, options: .regularExpression) else { return nil }
            return String(html[range].filter { $0.isNumber || $0 == "-" })
        }
        let total = counts.count == 2 ? counts[1] : nil
        let pages = number("pageNum")
        if pages == nil, let total, total > rows.size() { incomplete = true }
        return try HomeworkPage(tasks: tasks, incomplete: incomplete, rows: rows.size(), total: total,
                                number: number("nowPage"), pages: pages,
                                status: parameter("status"), topic: parameter("topicId"))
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
        guard let root = try JSONSerialization.jsonObject(with: data) as? Row,
              ["1", "true"].contains(ChaoxingInbox.string(root["status"]) ?? "") else {
            throw ChaoxingInboxError.invalidResponse
        }
        let ai = icon == .aiPractice
        let payload = ai ? (root["data"] as? Row)?["activeList"] : root["data"]
        guard let rows = payload as? [Row] else { throw ChaoxingInboxError.invalidResponse }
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
            guard let title, !title.isEmpty else { throw ChaoxingInboxError.invalidResponse }
            let end = int("endTime") ?? 0
            let deadline = end > 0 ? Date(timeIntervalSince1970: Double(end) / 1000) : nil
            return ChaoxingCourseTask(courseName: name, title: title, icon: icon,
                                      deadline: deadline, remainingText: nil)
        }
    }
}
