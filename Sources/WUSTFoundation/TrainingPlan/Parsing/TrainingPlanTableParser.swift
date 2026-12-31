import Foundation
import SwiftSoup

struct TrainingPlanTableParser {
    func parse(_ table: Element, depth: Int) throws -> TrainingPlanTable {
        guard depth <= 16 else { throw TrainingPlanError.contentTooLarge }
        let grid: HTMLTableGrid
        do { grid = try HTMLTableGrid(table) }
        catch HTMLTableGrid.Failure.contentTooLarge { throw TrainingPlanError.contentTooLarge }
        catch HTMLTableGrid.Failure.invalidTableStructure { throw TrainingPlanError.invalidTableStructure }
        let cells = try grid.cells.map { cell in
            TrainingPlanCell(row: cell.row, column: cell.column, rowSpan: cell.rowSpan,
                columnSpan: cell.columnSpan, isHeader: cell.element.tagName() == "th",
                blocks: try TrainingPlanContentParser().parse(cell.element.getChildNodes(), depth: depth))
        }
        let caption = try table.children().array().first(where: { $0.tagName() == "caption" })?.text()
        return TrainingPlanTable(caption: caption, rowCount: grid.rowCount, columnCount: grid.columnCount, cells: cells)
    }
}
