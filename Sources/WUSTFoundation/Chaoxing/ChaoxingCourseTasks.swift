import Foundation
import SwiftSoup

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
        let active = tasks.filter { !$0.isExpired(at: now) }.sorted {
            ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture)
        }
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

    func homework(_ html: String, reference: Date) throws -> [ChaoxingCourseTask] {
        let doc = try SwiftSoup.parse(html)
        let rows = try doc.select(".bottomList li")
        if let progress = try doc.select(".work-progress-box span").last()?.text(),
           let total = Int(progress.split(separator: "/").last ?? ""), total > rows.size() {
            throw ChaoxingInboxError.invalidResponse
        }
        guard !rows.isEmpty() || html.contains("暂无作业") || html.contains("0/0") else {
            throw ChaoxingInboxError.invalidResponse
        }
        return try rows.compactMap { row in
            guard try row.select(".icon-zy").first() != nil else { return nil }
            let state = try row.select(".status").text()
            let title = try row.select(".right-content p.overHidden2").text()
            guard !title.isEmpty, !state.isEmpty else { throw ChaoxingInboxError.invalidResponse }
            let time = try row.select(".time").text()
            guard !["已完成", "已交", "已批阅", "待批阅", "已提交", "已过期"].contains(state),
                  !time.contains("已截止"), !time.contains("已结束"), !time.contains("已过期") else { return nil }
            let remaining = time.contains("剩余") ? time : nil
            let deadline = remaining.flatMap { Self.countdown($0, reference: reference) }
            return ChaoxingCourseTask(courseName: name, title: title, icon: .homework,
                                      deadline: deadline, remainingText: remaining)
        }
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
