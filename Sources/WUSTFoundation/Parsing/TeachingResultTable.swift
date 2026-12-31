import Foundation
import SwiftSoup

struct TeachingResultTable {
    let columns: [String]
    let rows: [[String]]

    static func checkPagination(_ document: Document, unsupported: any Error) throws {
        for link in try document.select("a, button") {
            let label = try link.text().filter { !$0.isWhitespace }
            let rel = try link.attr("rel").lowercased().split(separator: " ")
            let aria = try link.attr("aria-label")
            let navigation = ["上一页", "下一页", "尾页", "末页"]
            guard navigation.contains(label) || navigation.contains(aria) || rel.contains("next") || rel.contains("prev") else { continue }
            if !link.hasAttr("disabled"), try link.attr("aria-disabled") != "true" {
                throw ParsingDiagnostics.failure(unsupported, "active pagination")
            }
        }
        let text = try document.body()?.text().folding(options: .widthInsensitive, locale: nil) ?? ""
        let pages = try NSRegularExpression(pattern: #"(?:共|第\s*\d+\s*/|总页数\s*:?)\s*([0-9]+)\s*页"#)
        for match in pages.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text), let count = Int(text[range]), count <= 1 else {
                throw ParsingDiagnostics.failure(unsupported, "multiple pages")
            }
        }
    }

    init(_ table: Element, aliases: [String: String], invalid: any Error, allowHeaderOnly: Bool = false) throws {
        let grid: HTMLTableGrid
        do { grid = try HTMLTableGrid(table) }
        catch { throw ParsingDiagnostics.failure(invalid, "invalid table spans") }
        let grouped = Dictionary(grouping: grid.cells, by: \.row)
        var headers = Array(repeating: "", count: grid.columnCount)
        var headerEnds = Array(repeating: 0, count: grid.columnCount)
        var headerCount = 0
        for index in 0..<grid.rowCount {
            guard let cells = grouped[index], cells.allSatisfy({ $0.element.tagName() == "th" }) else { break }
            headerCount += 1
            for cell in cells {
                guard try cell.element.select("table").isEmpty() else { throw invalid }
                for column in cell.column..<(cell.column + cell.columnSpan) {
                    headerEnds[column] = index + cell.rowSpan
                    headers[column] = ""
                }
                guard cell.columnSpan == 1 else { continue }
                let key = try cell.element.text().filter { !$0.isWhitespace }
                headers[cell.column] = aliases[key] ?? key
            }
        }
        guard headerCount > 0, headerEnds.allSatisfy({ $0 == headerCount }), !headers.contains(""), Set(headers).count == headers.count else { throw invalid }
        columns = headers
        var active = Array(repeating: (end: 0, value: ""), count: headers.count)
        var output = [[String]]()
        var empty = false
        for index in 0..<grid.rowCount {
            let cells = grouped[index] ?? []
            if index < headerCount {
                guard cells.allSatisfy({ $0.row + $0.rowSpan <= headerCount }) else { throw invalid }
                continue
            }
            if cells.isEmpty && active.allSatisfy({ $0.end <= index }) { continue }
            guard !empty, !cells.isEmpty else { throw invalid }
            if cells.count == 1, let cell = cells.first, cell.columnSpan == headers.count,
               cell.rowSpan == 1, cell.element.tagName() == "td", try cell.element.select("table").isEmpty(), try cell.element.text().filter({ !$0.isWhitespace }) == "未查询到数据" {
                guard output.isEmpty else { throw invalid }
                empty = true
                continue
            }
            for cell in cells {
                guard cell.element.tagName() == "td", cell.columnSpan == 1, try cell.element.select("table").isEmpty() else {
                    throw ParsingDiagnostics.failure(invalid, "ambiguous data cell")
                }
                active[cell.column] = (index + cell.rowSpan, try cell.element.text().trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard active.allSatisfy({ $0.end > index }) else { throw invalid }
            output.append(active.map(\.value))
        }
        guard allowHeaderOnly || empty || !output.isEmpty else { throw invalid }
        rows = output
    }
}
