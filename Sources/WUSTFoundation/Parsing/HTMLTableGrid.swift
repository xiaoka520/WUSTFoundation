import Foundation
import SwiftSoup

struct HTMLTableGrid {
    enum Failure: Error { case contentTooLarge, invalidTableStructure }
    struct Cell {
        let row, column, rowSpan, columnSpan: Int
        let element: Element
    }
    let cells: [Cell]
    let rowCount, columnCount: Int

    init(_ table: Element) throws {
        let rows = try table.select("tr").array().filter { row in
            var parent = row.parent()
            while let current = parent {
                if current.tagName() == "table" {
                    return current === table
                }
                parent = current.parent()
            }
            return false
        }
        guard !rows.isEmpty else { throw Failure.invalidTableStructure }
        guard rows.count <= 4096 else { throw Failure.contentTooLarge }
        var occupied = Set<Int>()
        var cells: [Cell] = []
        var columnCount = 0

        var groupEnd = 0
        for (rowIndex, row) in rows.enumerated() {
            var column = 0
            let rowGroup = row.parent()
            if rowIndex == groupEnd {
                while groupEnd < rows.count, rows[groupEnd].parent() === rowGroup { groupEnd += 1 }
            }
            let remainingGroupRows = groupEnd - rowIndex
            let elements = row.children().array().filter { ["td", "th"].contains($0.tagName()) }
            for element in elements {
                while column < 256, occupied.contains(rowIndex * 256 + column) { column += 1 }
                let rowSpan = try Self.span("rowspan", in: element, remainingRows: remainingGroupRows)
                let columnSpan = try Self.span("colspan", in: element, remainingRows: nil)
                guard rowSpan <= remainingGroupRows else {
                    throw Failure.invalidTableStructure
                }
                guard column < 256, columnSpan <= 256 - column else {
                    throw Failure.contentTooLarge
                }
                guard rowSpan * columnSpan <= 262_144 - occupied.count else {
                    throw Failure.contentTooLarge
                }
                for coveredRow in rowIndex..<(rowIndex + rowSpan) {
                    for coveredColumn in column..<(column + columnSpan) {
                        guard occupied.insert(coveredRow * 256 + coveredColumn).inserted else {
                            throw Failure.invalidTableStructure
                        }
                    }
                }
                cells.append(Cell(row: rowIndex, column: column, rowSpan: rowSpan,
                                  columnSpan: columnSpan, element: element))
                column += columnSpan
                columnCount = max(columnCount, column)
            }
        }
        guard columnCount > 0 else { throw Failure.invalidTableStructure }
        self.cells = cells
        self.rowCount = rows.count
        self.columnCount = columnCount
    }

    private static func span(_ attribute: String, in element: Element, remainingRows: Int?) throws -> Int {
        guard element.hasAttr(attribute) else { return 1 }
        let raw = try element.attr(attribute).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(raw), value >= 0 else { throw Failure.invalidTableStructure }
        if value == 0, let remainingRows { return remainingRows }
        guard value > 0 else { throw Failure.invalidTableStructure }
        return value
    }
}

extension HTMLTableGrid {
    /// Physical columns keyed by normalized leaf headers. Group headers never supply field values.
    func header(_ names: [String], aliases: [String: String] = [:]) throws -> (row: Int, columns: [Int])? {
        var match: (Int, [Int])?
        let required = Set(names)
        var rows = [Int: [String: [Int]]]()
        for cell in cells where cell.columnSpan == 1 {
            let label = try cell.element.text().filter { !$0.isWhitespace }
            let name = aliases[label] ?? label
            guard required.contains(name), try cell.element.select("table").isEmpty() else { continue }
            rows[cell.row + cell.rowSpan - 1, default: [:]][name, default: []].append(cell.column)
        }
        for (row, fields) in rows where fields.count == required.count {
            guard match == nil, fields.values.allSatisfy({ $0.count == 1 }) else { throw Failure.invalidTableStructure }
            match = (row, names.compactMap { fields[$0]?.first })
        }
        return match
    }

    /// Expand only vertical spans. A value covering two business fields is ambiguous.
    func records(after header: Int, columns: [Int], ignoringFullWidthNotes: Bool = false) throws -> [[Cell]] {
        let grouped = Dictionary(grouping: cells, by: \.row)
        var active = [Int: Cell]()
        var output = [[Cell]]()
        for index in (header + 1)..<rowCount {
            let current = grouped[index] ?? []
            active = active.filter { $0.value.row + $0.value.rowSpan > index }
            if ignoringFullWidthNotes, current.count == 1, current.first?.columnSpan == columnCount { continue }
            for cell in current {
                for column in columns where (cell.column..<(cell.column + cell.columnSpan)).contains(column) {
                    guard cell.columnSpan == 1, try cell.element.select("table").isEmpty() else { throw Failure.invalidTableStructure }
                    active[column] = cell
                }
            }
            let row = columns.compactMap { active[$0] }
            guard row.count == columns.count else { throw Failure.invalidTableStructure }
            output.append(row)
        }
        return output
    }
}
