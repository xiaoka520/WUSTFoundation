import Foundation
import SwiftSoup

/// 基于星期表头、周次和节次解析课表。
public struct TimetableParser: Sendable {
    /// 创建可离线读取学期选项和课程安排的解析器。
    public init() {}

    private func readOptionalField(
        in element: Element,
        title: String
    ) throws -> String? {
        let fields = try element.select("font[title=\"\(title)\"]")
        guard !fields.isEmpty else {
            return nil
        }
        let text = try fields.text().trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if text.isEmpty {
            return nil
        } else {
            return text
        }
    }

    private func parseCourseBlock(
        from element: Element,
        weekday: Weekday,
        maxWeek: Int,
        maxSection: Int
    ) throws -> CourseMeeting {
        let name = element.ownText()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw TimetableError.missingCourseName
        }

        let timeElements = try element.select("font[title=\"周次(节次)\"]")
        guard !timeElements.isEmpty else {
            throw TimetableError.missingCourseTime
        }
        guard timeElements.count == 1 else {
            throw TimetableError.invalidTimeFormat
        }
        guard let timeElement = timeElements.first() else {
            throw TimetableError.invalidTimeFormat
        }

        let timeText = try timeElement.text()
        let time = try TimetableTimeParser().parse(
            from: timeText,
            maxWeek: maxWeek,
            maxSection: maxSection
        )
        let teacher = try readOptionalField(in: element, title: "老师")
        let teachingClass = try readOptionalField(in: element, title: "课堂名称")
        let location = try readOptionalField(in: element, title: "教室")
        return CourseMeeting(
            name: name,
            weekday: weekday,
            weeks: time.weeks,
            sections: time.sections,
            teacher: teacher,
            teachingClass: teachingClass,
            location: location
        )
    }

    /// 按学期和允许的最大周次、节次解析上课安排。
    public func parse(
        from html: String,
        term: AcademicTerm,
        maxWeek: Int,
        maxSection: Int
    ) throws -> Timetable {
        do { return try parseCore(from: html, term: term, maxWeek: maxWeek, maxSection: maxSection) }
        catch { throw WUSTOperation.timetable.outward(error) }
    }

    func parseCore(
        from html: String,
        term: AcademicTerm,
        maxWeek: Int,
        maxSection: Int
    ) throws -> Timetable {
        guard maxWeek > 0 && maxSection > 0 else {
            throw TimetableError.invalidNumberList
        }

        let document = try SwiftSoup.parse(html)
        let tables = try document.select("table[id=kbtable]").array()
        guard let table = tables.first else { throw TimetableError.tableNotFound }
        guard tables.count == 1 else { throw TimetableError.invalidTableStructure }
        try TeachingResultTable.checkPagination(document, unsupported: TimetableError.invalidTableStructure)
        if try document.select("select[id=xnxq01id]").size() > 0 {
            let terms = try parseAcademicTermsCore(from: html)
            guard terms.terms.contains(where: { $0.id == term.id }),
                  terms.selectedTermID == nil || terms.selectedTermID == term.id else { throw TimetableError.invalidTableStructure }
        }
        let days = ["一", "二", "三", "四", "五", "六", "日"]
        let names = days.map { "星期" + $0 }
        var aliases = Dictionary(uniqueKeysWithValues: days.map { ("周" + $0, "星期" + $0) })
        aliases["星期天"] = "星期日"
        aliases["周天"] = "星期日"
        let grid: HTMLTableGrid
        let columns: [Int]
        do {
            grid = try HTMLTableGrid(table)
            guard let header = try grid.header(names, aliases: aliases), header.row == 0 else {
                throw TimetableError.invalidTableStructure
            }
            columns = header.columns
        } catch { throw TimetableError.invalidTableStructure }
        var meetings: [CourseMeeting] = []
        var seen = Set<CourseMeeting>()
        var courseRowCount = 0

        let grouped = Dictionary(grouping: grid.cells, by: \.row)
        var active = [Int: (end: Int, element: Element)]()
        for index in 1..<grid.rowCount {
            active = active.filter { $0.value.end > index }
            for cell in grouped[index] ?? [] {
                let entries = try cell.element.select(".kbcontent:not(.sykb2)").array()
                guard !entries.isEmpty else { continue }
                guard entries.count == 1, cell.columnSpan == 1, columns.contains(cell.column),
                      try cell.element.select("table").isEmpty(), let entry = entries.first else {
                    throw TimetableError.invalidTableStructure
                }
                active[cell.column] = (index + cell.rowSpan, entry)
            }
            if active.isEmpty { continue }
            guard active.count == 7 else { throw TimetableError.invalidTableStructure }
            courseRowCount += 1
            for (day, column) in columns.enumerated() {
                guard let cell = active[column]?.element, let weekday = Weekday(rawValue: day + 1) else {
                    throw TimetableError.invalidTableStructure
                }
                let fragments = try cell.html()
                    .components(separatedBy: "---------------------")

                for fragment in fragments {
                    let fragmentDocument = try SwiftSoup.parseBodyFragment(fragment)
                    guard let block = fragmentDocument.body() else {
                        throw TimetableError.invalidTableStructure
                    }

                    let blockText = try block.text()
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if blockText.isEmpty {
                        continue
                    }

                    let meeting = try parseCourseBlock(
                        from: block,
                        weekday: weekday,
                        maxWeek: maxWeek,
                        maxSection: maxSection
                    )
                    if seen.insert(meeting).inserted {
                        meetings.append(meeting)
                    }
                }
            }
        }

        guard courseRowCount > 0 else {
            throw TimetableError.invalidTableStructure
        }

        let sortedMeetings = meetings.sorted { left, right in
            if left.weekday != right.weekday {
                return left.weekday.rawValue < right.weekday.rawValue
            }

            let leftStart = left.sections.first ?? 0
            let rightStart = right.sections.first ?? 0
            if leftStart != rightStart {
                return leftStart < rightStart
            }

            if left.name != right.name {
                return left.name < right.name
            }
            if left.sections != right.sections {
                return left.sections.lexicographicallyPrecedes(right.sections)
            }
            if left.weeks != right.weeks {
                return left.weeks.lexicographicallyPrecedes(right.weeks)
            }
            let leftFields = [
                left.teacher ?? "", left.teachingClass ?? "",
                left.location ?? "", left.courseID ?? ""
            ]
            let rightFields = [
                right.teacher ?? "", right.teachingClass ?? "",
                right.location ?? "", right.courseID ?? ""
            ]
            return leftFields.lexicographicallyPrecedes(rightFields)
        }

        return Timetable(term: term, meetings: sortedMeetings)
    }

    /// 读取学期选项和页面选中的学期，保留原始学期标识。
    public func parseAcademicTerms(
        from html: String
    ) throws -> AcademicTermList {
        do { return try parseAcademicTermsCore(from: html) }
        catch { throw WUSTOperation.timetable.outward(error) }
    }

    func parseAcademicTermsCore(
        from html: String
    ) throws -> AcademicTermList {
        let document = try SwiftSoup.parse(html)

        let selects = try document.select("select[id=xnxq01id]").array()
        guard selects.count == 1, let select = selects.first else {
            throw TimetableError.invalidTableStructure
        }

        let options = try select.select("option").array()
        var terms: [AcademicTerm] = []
        var selectedTermID: String? = nil
        for option in options {
            let id = try option.attr("value")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = try option.text()
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !id.isEmpty && !name.isEmpty, !terms.contains(where: { $0.id == id }) else {
                throw TimetableError.invalidTableStructure
            }

            let term = AcademicTerm(id: id, name: name)
            terms.append(term)

            if option.hasAttr("selected") {
                guard selectedTermID == nil else {
                    throw TimetableError.invalidTableStructure
                }
                selectedTermID = id
            }
        }
        guard !terms.isEmpty else {
            throw TimetableError.invalidTableStructure
        }

        return AcademicTermList(
            terms: terms,
            selectedTermID: selectedTermID
        )
    }
}
