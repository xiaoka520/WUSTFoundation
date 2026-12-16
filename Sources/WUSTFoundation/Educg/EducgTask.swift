import Foundation
import SwiftSoup

/// A task advertised on the current student's homepage. No submission status is inferred.
public struct EducgTask: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case assignment, exam, experiment, other }

    public let id: String
    public let kind: Kind
    public let category: String
    public let title: String
    public let startTime: Date
    public let deadline: Date
}

enum EducgHome {
    // Only follow known read-only panel routes. Never execute script or request
    // arbitrary URLs found in a course page, assignment link or announcement.
    private static let panels = [
        "activeAssignsDIV": "assignment/mainActiveAssigns.jsp",
        "activeGraphLearnDIV": "assignment/mainActiveAILearn.jsp",
        "activePersonalDIV": "assignment/mainActivePersonal.jsp",
        "activeEXPsDIV": "exp/mainActiveEXPs.jsp",
        "activeDefenseDIV": "exam/defense/mainActiveDefenses.jsp",
        "activeMOOCsDIV": "MOOC/mainActiveMOOCs.jsp",
        "activeContestsDIV": "pages/contest/mainActiveContests.jsp"
    ]

    static func paths(in doc: Document) throws -> [String] {
        let load = try NSRegularExpression(
            pattern: ##"\$\s*\(\s*["']#(\w+)["']\s*\)\s*\.load\s*\(\s*["']/?([^"']+)["']"##
        )
        var paths: [String] = []
        for script in try doc.select("script") {
            let source = script.data() as NSString
            for match in load.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
                let id = source.substring(with: match.range(at: 1))
                guard let path = panels[id], try doc.getElementById(id) != nil else { continue }
                guard path == source.substring(with: match.range(at: 2)) else { throw EducgError.invalidPage }
                if !paths.contains(path) { paths.append(path) }
            }
        }
        return paths
    }

    static func tasks(in doc: Document, now: Date,
                      fetch: @escaping @Sendable (String, Date) async throws -> [EducgTask]) async throws -> [EducgTask] {
        let routes = try paths(in: doc)
        let inline = try parse(doc, now: now)
        guard !routes.isEmpty else { return inline }
        // Keep declaration order deterministic even when two panels contain the same task.
        let batches = try await withThrowingTaskGroup(of: (Int, [EducgTask]).self) { group in
            for (index, path) in routes.enumerated() {
                group.addTask {
                    try Task.checkCancellation()
                    return (index, try await fetch(path, now))
                }
            }
            var batches = Array(repeating: [EducgTask](), count: routes.count)
            for try await (index, tasks) in group { batches[index] = tasks }
            return batches
        }
        try Task.checkCancellation()
        var result = Dictionary(uniqueKeysWithValues: inline.map { ($0.id, $0) })
        for batch in batches {
            for task in batch { result[task.id] = task }
        }
        return sorted(result)
    }

    static func parse(_ doc: Document, now: Date) throws -> [EducgTask] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let period = try NSRegularExpression(
            pattern: #"(云实验|作业|考试|实验|测验|任务|练习|竞赛|比赛)时间\s*[：:]\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\s*(?:-|至|~|—)\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})"#
        )
        var result: [String: EducgTask] = [:]
        var parsedCards = 0
        for link in try doc.select("a[href]") {
            let action = try link.text()
            guard action.hasPrefix("进入"), action.count > 2 else { continue }
            var container = link.parent()
            var parsed = false
            while let card = container, card.tagName() != "body" {
                let text = try card.text()
                let ranges = period.matches(in: text, range: NSRange(text.startIndex..., in: text))
                if ranges.count > 1 { break }
                if let match = ranges.first {
                    let source = text as NSString
                    let category = source.substring(with: match.range(at: 1))
                    var title = source.substring(to: match.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                    if title.hasPrefix(category), title != category {
                        title = String(title.dropFirst(category.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if !title.isEmpty && title != category {
                        guard let start = formatter.date(from: source.substring(with: match.range(at: 2))),
                              let end = formatter.date(from: source.substring(with: match.range(at: 3))),
                              start <= end else { throw EducgError.invalidPage }
                        let kind: EducgTask.Kind = switch category {
                        case "作业": .assignment
                        case "考试": .exam
                        case "实验", "云实验": .experiment
                        default: .other
                        }
                        let href = try link.attr("href")
                        let assignmentID = URLComponents(string: href)?.queryItems?.first { $0.name == "assignID" }?.value
                        let id: String
                        if kind == .assignment, let assignmentID, !assignmentID.isEmpty, assignmentID.allSatisfy(\.isNumber) {
                            id = "assignment-" + assignmentID
                        } else {
                            id = "\(category)-\(title)-\(Int(start.timeIntervalSince1970))"
                        }
                        if end > now {
                            result[id] = EducgTask(id: id, kind: kind, category: category, title: title,
                                                   startTime: start, deadline: end)
                        }
                        parsedCards += 1
                        parsed = true
                        break
                    }
                }
                container = card.parent()
            }
            if !parsed {
                throw EducgError.invalidPage
            }
        }
        if let body = doc.body() {
            let text = try body.text()
            guard period.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) <= parsedCards
            else { throw EducgError.invalidPage }
        }
        return sorted(result)
    }

    private static func sorted(_ result: [String: EducgTask]) -> [EducgTask] {
        result.values.sorted {
            if $0.deadline != $1.deadline { return $0.deadline < $1.deadline }
            if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return $0.id < $1.id
        }
    }
}
