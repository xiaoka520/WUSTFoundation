import Foundation
import SwiftSoup

public struct GradeParser: Sendable {
    public init() {}

    public func parse(from html: String, query: GradeQuery = GradeQuery()) throws -> GradeReport {
        do { return try parseCore(from: html, query: query) }
        catch { throw WUSTOperation.grade.outward(error) }
    }

    func parseCore(from html: String, query: GradeQuery = GradeQuery()) throws -> GradeReport {
        let document = try SwiftSoup.parse(html)
        let tables = try document.select("table[id=dataList]").array()
        guard let table = tables.first else { throw ParsingDiagnostics.failure(GradeError.tableNotFound, "missing dataList") }
        guard tables.count == 1 else { throw GradeError.invalidTableStructure }
        let result = try TeachingResultTable(table, aliases: ["学年学期": "开课学期"],
                                             invalid: GradeError.invalidTableStructure)
        let columns = result.columns
        guard !columns.contains(""), Set(columns).count == columns.count,
              ["开课学期", "课程编号", "课程名称", "成绩"].allSatisfy(columns.contains) else {
            throw ParsingDiagnostics.failure(GradeError.invalidTableStructure, "missing, blank or duplicate column")
        }
        try TeachingResultTable.checkPagination(document, unsupported: GradeError.unsupportedPagination)
        let name = query.courseName.trimmingCharacters(in: .whitespacesAndNewlines)
        var records: [GradeRecord] = []
        for values in result.rows {
            let fields = zip(columns, values).map { GradeField(name: $0.0, value: $0.1) }
            let record = GradeRecord(fields: fields)
            guard !record.termID.isEmpty, !record.courseID.isEmpty, !record.courseName.isEmpty else {
                throw ParsingDiagnostics.failure(GradeError.invalidTableStructure, "empty term, course ID or course name")
            }
            if let termID = query.termID, !termID.isEmpty, record.termID != termID {
                throw ParsingDiagnostics.failure(GradeError.selectionNotReflected, "term mismatch")
            }
            if !name.isEmpty, !record.courseName.localizedCaseInsensitiveContains(name) {
                throw ParsingDiagnostics.failure(GradeError.selectionNotReflected, "course name mismatch")
            }
            records.append(record)
        }
        return GradeReport(query: query, columns: columns, records: records)
    }
}
