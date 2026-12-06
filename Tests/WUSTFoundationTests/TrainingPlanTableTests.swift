import Foundation
import Testing
@testable import WUSTFoundation

struct TrainingPlanTableTests {
    @Test func indexedLookupMatchesLinearPredicateForSpansGapsAndBounds() {
        let table = TrainingPlanTable(caption: "合并单元格", rowCount: 4, columnCount: 4, cells: [
            cell(0, 0, "课程性质", isHeader: true),
            cell(0, 1, "课程", columnSpan: 2, isHeader: true),
            cell(0, 3, "学分", isHeader: true),
            cell(1, 0, "必修", rowSpan: 2),
            cell(1, 1, "高等数学"),
            cell(1, 2, "上"),
            cell(1, 3, "5"),
            cell(2, 1, "线性代数"),
            cell(2, 2, "下"),
            cell(2, 3, "3"),
            cell(3, 0, "选修"),
            cell(3, 1, "人工智能"),
            cell(3, 3, "2"),
            cell(1, 1, "溢出", rowSpan: Int.max, columnSpan: Int.max)
        ])
        for row in -1...table.rowCount {
            for column in -1...table.columnCount {
                #expect(table.cell(atRow: row, column: column) == referenceCell(in: table, row: row, column: column))
            }
            let rowCells = table.cells(inRow: row)
            if row >= 0 && row < table.rowCount {
                #expect(rowCells.count == table.columnCount)
                for column in 0..<table.columnCount {
                    #expect(rowCells[column] == referenceCell(in: table, row: row, column: column))
                }
            } else {
                #expect(rowCells.isEmpty)
            }
        }
        #expect(TrainingPlanTable(caption: nil, rowCount: 0, columnCount: 0, cells: []).cells(inRow: 0).isEmpty)
        let huge = TrainingPlanTable(caption: nil, rowCount: 2_048, columnCount: 1_024, cells: [cell(1_500, 700, "far")])
        #expect(huge.cell(atRow: 1_500, column: 700)?.text == "far")
        #expect(huge.cells(inRow: 1_500)[700]?.text == "far")
    }

    @Test func encodedFormatEqualityAndTextRemainCompatible() throws {
        let table = TrainingPlanTable(caption: "学分", rowCount: 2, columnCount: 2, cells: [
            cell(0, 0, "课程", isHeader: true),
            cell(0, 1, "学分", isHeader: true),
            cell(1, 0, "多行\n课程"),
            cell(1, 1, "4")
        ])
        let data = try JSONEncoder().encode(table)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["caption", "rowCount", "columnCount", "cells"])
        let decoded = try JSONDecoder().decode(TrainingPlanTable.self, from: data)
        #expect(decoded == table && decoded.hashValue == table.hashValue)
        #expect(decoded.text == table.text)
        #expect(table.text == "学分\n课程\t学分\n多行 课程\t4")
        let legacy = Data(#"{"rowCount":1,"columnCount":1,"cells":[]}"#.utf8)
        #expect(try JSONDecoder().decode(TrainingPlanTable.self, from: legacy).caption == nil)
    }

    @Test func readingEveryCoordinateOfALargeTableStaysFast() {
        let rows = 1_000, columns = 100
        let table = TrainingPlanTable(caption: nil, rowCount: rows, columnCount: columns,
                                      cells: (0..<rows).flatMap { row in
            (0..<columns).map { cell(row, $0, "r\(row)c\($0)", isHeader: row == 0) }
        })
        let clock = ContinuousClock()
        let start = clock.now
        var found = 0
        for row in 0..<rows {
            for cell in table.cells(inRow: row) where cell != nil { found += 1 }
        }
        #expect(found == rows * columns)
        #expect(start.duration(to: clock.now) < .seconds(5))
    }

    private func cell(_ row: Int, _ column: Int, _ text: String,
                      rowSpan: Int = 1, columnSpan: Int = 1, isHeader: Bool = false) -> TrainingPlanCell {
        TrainingPlanCell(row: row, column: column, rowSpan: rowSpan, columnSpan: columnSpan,
                         isHeader: isHeader, blocks: [.paragraph(text: text)])
    }

    private func referenceCell(in table: TrainingPlanTable, row: Int, column: Int) -> TrainingPlanCell? {
        guard row >= 0, row < table.rowCount, column >= 0, column < table.columnCount else { return nil }
        return table.cells.first {
            row >= $0.row && row - $0.row < $0.rowSpan && column >= $0.column && column - $0.column < $0.columnSpan
        }
    }
}
