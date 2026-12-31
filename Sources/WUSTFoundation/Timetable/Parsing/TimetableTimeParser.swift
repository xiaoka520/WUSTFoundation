import Foundation

/// The observer receives schema constants only, never course data or the original text.
public enum TimetableTimeDiagnostic {
    /// 课表时间表达式中出现问题的字段。
    public enum Field: String, Sendable {
        /// 上课周次。
        case weeks
        /// 上课节次。
        case sections
        /// 课程时间。
        case time
    }
    /// 无法解析周次或节次的具体原因。
    public enum Reason: String, Sendable {
        /// 当前格式不受支持。
        case unsupportedFormat
        /// 列表中存在空白分段。
        case emptySegment
        /// 无法解析为要求的数值。
        case invalidNumber
        /// 范围边界或顺序无效。
        case invalidRange
        /// 数值超出允许范围。
        case outOfBounds
        /// 筛选单双周后没有有效周次。
        case emptyParity
    }

    /// 本次查询生成的报告。
    @TaskLocal public static var report: (@Sendable (Field, Reason) -> Void)?
}

struct TimetableTimeParser {
    private enum Parity {
        case odd, even

        func includes(_ week: Int) -> Bool {
            week.isMultiple(of: 2) == (self == .even)
        }
    }

    private func failure(_ field: TimetableTimeDiagnostic.Field, _ reason: TimetableTimeDiagnostic.Reason) -> TimetableError {
        TimetableTimeDiagnostic.report?(field, reason)
        let error: TimetableError = field == .time ? .invalidTimeFormat : .invalidNumberList
        return ParsingDiagnostics.failure(error, "field=\(field.rawValue) reason=\(reason.rawValue)")
    }

    func parseNumberList(
        from text: String,
        upperBound: Int,
        field: TimetableTimeDiagnostic.Field = .weeks
    ) throws -> [Int] {
        var result = Set<Int>()
        for segment in text.split(separator: ",", omittingEmptySubsequences: false) {
            let part = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { throw failure(field, .emptySegment) }
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false)

            func number(_ bound: Substring) throws -> Int {
                let digits = bound.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let value = Int(digits) else {
                    throw failure(field, .invalidNumber)
                }
                guard value >= 1, value <= upperBound else { throw failure(field, .outOfBounds) }
                return value
            }

            // Two endpoints denote a range. Longer section lists enumerate each
            // period explicitly, so gaps must survive and weeks stay strict.
            if bounds.count > 2 {
                guard field == .sections else { throw failure(field, .invalidRange) }
                var previous = 0
                for bound in bounds {
                    let value = try number(bound)
                    guard value >= previous else { throw failure(field, .invalidRange) }
                    result.insert(value)
                    previous = value
                }
                continue
            }
            let start = try number(bounds[0])
            let end = bounds.count == 2 ? try number(bounds[1]) : start
            guard start <= end else { throw failure(field, .invalidRange) }
            result.formUnion(start...end)
        }
        return result.sorted()
    }

    func parse(
        from text: String,
        maxWeek: Int,
        maxSection: Int
    ) throws -> (weeks: [Int], sections: [Int]) {
        let normalized = text.folding(options: .widthInsensitive, locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "~", with: "-")
        guard let marker = normalized.firstIndex(of: "("),
              let close = normalized[marker...].firstIndex(of: ")") else {
            throw failure(.time, .unsupportedFormat)
        }
        let parity: Parity?
        switch normalized[marker...close] {
        case "(周)": parity = nil
        case "(单周)": parity = .odd
        case "(双周)": parity = .even
        default: throw failure(.time, .unsupportedFormat)
        }
        let weekText = String(normalized[..<marker])
        let sectionsText = normalized[normalized.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard sectionsText.hasPrefix("["), sectionsText.hasSuffix("节]") else {
            throw failure(.time, .unsupportedFormat)
        }
        var weeks = try parseNumberList(from: weekText, upperBound: maxWeek)
        if let parity {
            weeks = weeks.filter(parity.includes)
            guard !weeks.isEmpty else { throw failure(.weeks, .emptyParity) }
        }
        let sections = try parseNumberList(from: String(sectionsText.dropFirst().dropLast(2)),
                                           upperBound: maxSection, field: .sections)
        return (weeks, sections)
    }
}
