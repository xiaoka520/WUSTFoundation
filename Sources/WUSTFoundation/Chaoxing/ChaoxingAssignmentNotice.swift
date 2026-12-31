import Foundation
import SwiftSoup
/// 作业通知的标识、正文及可用的截止时间。
public struct ChaoxingAssignmentNotice: Sendable, Equatable {
    /// 通知原始标识。
    public let noticeID: String?
    /// 条目的展示标题。
    public let title: String
    /// 正文内容。
    public let content: String
    /// 服务给出的截止时间。
    public let deadline: Date?
    /// 判断截止时间是否已到，未提供截止时间时返回 false。
    public func isExpired(at date: Date = Date()) -> Bool {
        deadline.map { $0 <= date } ?? false
    }
    init?(row: [String: Any]) throws {
        guard let title = row["title"] as? String else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("作业：") || trimmed.hasPrefix("作业:") else { return nil }
        self.title = title
        noticeID = ChaoxingInbox.string(row["id"] ?? row["noticeId"])
        let body = row["content"] as? String ?? ""
        content = try SwiftSoup.parseBodyFragment(body).text()
        deadline = Self.parseDeadline(content)
    }
    private static func parseDeadline(_ content: String) -> Date? {
        let pattern = #"(?:结束时间|截止时间)\s*[:：]\s*([0-9]{4}-[0-9]{1,2}-[0-9]{1,2})\s*([0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)(?![0-9:])"#
        guard let match = try? NSRegularExpression(pattern: pattern)
            .firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
              let day = Range(match.range(at: 1), in: content),
              let time = Range(match.range(at: 2), in: content) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = content[time].count > 5 ? "yyyy-M-d H:mm:ss" : "yyyy-M-d H:mm"
        return formatter.date(from: "\(content[day]) \(content[time])")
    }
}
