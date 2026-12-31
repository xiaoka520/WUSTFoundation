import Foundation
import SwiftSoup

struct TeachingResultTable {
    let columns: [String]
    let rows: [[String]]
    // The evaluation list also needs the original anchors after column mapping.
    let elements: [[Element]]

    static func checkPagination(_ document: Document, unsupported: any Error) throws {
        for link in try document.select("a, button, input[type=button], input[type=submit], link[rel]") {
            let label = try (link.tagName() == "input" ? link.attr("value") : link.text()).filter { !$0.isWhitespace }
            let rel = try link.attr("rel").lowercased().split(separator: " ")
            let aria = try link.attr("aria-label").filter { !$0.isWhitespace }
            let navigation = ["上一页", "下一页", "尾页", "末页"]
            guard navigation.contains(label) || navigation.contains(aria) || rel.contains("next") || rel.contains("prev") else { continue }
            if !link.hasAttr("disabled"), try link.attr("aria-disabled") != "true", try !link.hasClass("disabled") {
                throw ParsingDiagnostics.failure(unsupported, "active pagination")
            }
        }
        // Some deployments expose only numbered links or a page selector.
        for pager in try document.select(".pagination, .pager, [aria-label=分页], [role=navigation][aria-label=翻页]") {
            for link in try pager.select("a[href], button, option") {
                let raw = try link.text().filter { !$0.isWhitespace }.folding(options: .widthInsensitive, locale: nil)
                if !raw.isEmpty, raw.allSatisfy({ $0.isNumber }), raw != "1" {
                    throw ParsingDiagnostics.failure(unsupported, "numbered pagination")
                }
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

    /// Only compare controls explicitly echoed by the result page, including empty results.
    static func checkSelection(_ document: Document, expected: [String: String], mismatch: any Error) throws {
        for (name, value) in expected {
            let controls = try document.select("input[name=\(name)], select[name=\(name)]")
            var echoes = [String]()
            for control in controls {
                if control.tagName() == "select" {
                    for option in try control.select("option[selected]") { echoes.append(try option.val()) }
                } else {
                    let type = try control.attr("type").lowercased()
                    if ["checkbox", "radio"].contains(type), !control.hasAttr("checked") { continue }
                    echoes.append(try control.val())
                }
            }
            guard echoes.allSatisfy({ $0 == value }) else { throw mismatch }
        }
    }

    init(_ table: Element, aliases: [String: String], invalid: any Error, allowHeaderOnly: Bool = false, evaluation: Bool = false) throws {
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
        var active = Array(repeating: (end: 0, value: "", element: Element?.none), count: headers.count)
        var mapped = [[Element]]()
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
            if cells.count == 1, let cell = cells.first,
               cell.columnSpan == headers.count || (evaluation && cell.columnSpan == 1),
               cell.rowSpan == 1, cell.element.tagName() == "td", try cell.element.select("table").isEmpty() {
                let marker = try cell.element.text().filter { !$0.isWhitespace }
                if ["未查询到数据", "暂无数据", "暂无数据！", "未查询到数据！"].contains(marker) {
                    guard output.isEmpty else { throw invalid }
                    empty = true
                    continue
                }
            }
            for cell in cells {
                guard cell.element.tagName() == "td", cell.columnSpan == 1, try cell.element.select("table").isEmpty() else {
                    throw ParsingDiagnostics.failure(invalid, "ambiguous data cell")
                }
                if evaluation && headers[cell.column] == "操作" && cell.rowSpan != 1 { throw invalid }
                let value = try cell.element.text().trimmingCharacters(in: .whitespacesAndNewlines)
                active[cell.column] = (index + cell.rowSpan, value, cell.element)
            }
            guard active.allSatisfy({ $0.end > index }) else { throw invalid }
            if evaluation { mapped.append(active.compactMap(\.element)) }
            output.append(active.map(\.value))
        }
        guard allowHeaderOnly || empty || !output.isEmpty else { throw invalid }
        elements = mapped
        rows = output
    }
}
