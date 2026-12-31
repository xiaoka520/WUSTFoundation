import Foundation
import SwiftSoup

/// 将查询结果中的两类考试表按表头映射为考试安排。
public struct ExamParser: Sendable {
    /// 创建无需网络即可解析双表考试页面的解析器。
    public init() {}

    /// 按查询条件解析考试安排页面。无法确认表头对应关系或列表完整性时抛出错误。
    public func parse(from html: String, query: ExamQuery) throws -> ExamSchedule {
        do { return try parseCore(from: html, query: query) }
        catch { throw WUSTOperation.exam.outward(error) }
    }

    func parseCore(from html: String, query: ExamQuery) throws -> ExamSchedule {
        guard !query.termID.isEmpty else { throw ParsingDiagnostics.failure(ExamError.invalidQuery, "empty term") }
        let document = try SwiftSoup.parse(html)
        try TeachingResultTable.checkSelection(document, expected: [
            "xnxqid": query.termID, "xqlb": query.categoryID ?? ""
        ], mismatch: ExamError.selectionNotReflected)
        let tables = try document.select("table[id=dataList]").array()
        guard !tables.isEmpty else { throw ParsingDiagnostics.failure(ExamError.tableNotFound, "missing dataList") }
        guard tables.count == 2 else { throw ParsingDiagnostics.failure(ExamError.invalidTableStructure, "tables=\(tables.count) expected=2") }
        try TeachingResultTable.checkPagination(document, unsupported: ExamError.unsupportedPagination)
        let lists = try tables.map { try parseTable($0, query: query) }
        guard Set(lists.map(\.source)) == Set<ExamArrangementSource>([.centralized, .selfRequested]) else {
            throw ParsingDiagnostics.failure(ExamError.invalidTableStructure, "duplicate arrangement source")
        }
        return ExamSchedule(query: query, lists: lists)
    }

    private func parseTable(_ table: Element, query: ExamQuery) throws -> ExamArrangementList {
        let result = try TeachingResultTable(table, aliases: ["课程编码": "课程编号", "开课学期": "学年学期"],
                                             invalid: ExamError.invalidTableStructure)
        let columns = result.columns
        let required = ["学年学期", "课程编号", "课程名称", "周次", "星期", "节次", "时间", "座位号", "场地", "校区"]
        guard !columns.contains(""), Set(columns).count == columns.count,
              required.allSatisfy(columns.contains) else { throw ParsingDiagnostics.failure(ExamError.invalidTableStructure, "missing, blank or duplicate column") }
        let source: ExamArrangementSource = columns.contains("考试场次") ? .centralized : .selfRequested
        var arrangements: [ExamArrangement] = []
        for values in result.rows {
            let fields = zip(columns, values).map { ExamField(name: $0.0, value: $0.1) }
            let timeText = fields.first { $0.name == "时间" }?.value ?? ""
            let arrangement = ExamArrangement(source: source, fields: fields, timeRange: ExamTimeParser().parse(timeText))
            guard !arrangement.courseID.isEmpty, !arrangement.courseName.isEmpty, !arrangement.termID.isEmpty else {
                throw ParsingDiagnostics.failure(ExamError.invalidTableStructure, "empty term, course ID or course name")
            }
            guard arrangement.termID == query.termID else { throw ParsingDiagnostics.failure(ExamError.selectionNotReflected, "term mismatch") }
            arrangements.append(arrangement)
        }
        return ExamArrangementList(source: source, columns: columns, arrangements: arrangements)
    }
}
