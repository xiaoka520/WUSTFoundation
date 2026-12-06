import Foundation

public struct TrainingPlanTable: Codable, Hashable, Sendable {
    public let caption: String?
    public let rowCount: Int
    public let columnCount: Int
    public let cells: [TrainingPlanCell]

    /// Row-major owner grid: `ownerGrid[row * columnCount + column]` is the index in `cells` of the
    /// first cell covering that coordinate, or `-1` when nothing covers it.
    ///
    /// Built once so that `cell(atRow:column:)` is O(1) instead of a linear scan. Rendering a whole
    /// table used to be O(cells × coordinates); with the grid it is O(cells + coordinates).
    /// `nil` only for tables too large to index safely, which fall back to the linear scan.
    private let ownerGrid: [Int32]?

    /// Largest coordinate grid that is indexed eagerly (4096 rows × 256 columns, the parser's limit).
    /// Int32 slots keep the worst case at 4 MB; a hand-built table above the limit keeps the
    /// original linear lookup rather than risking an oversized allocation.
    private static let maximumIndexedArea = 1_048_576

    public init(caption: String?, rowCount: Int, columnCount: Int, cells: [TrainingPlanCell]) {
        self.caption = caption
        self.rowCount = rowCount
        self.columnCount = columnCount
        self.cells = cells
        self.ownerGrid = Self.makeOwnerGrid(rowCount: rowCount, columnCount: columnCount, cells: cells)
    }

    /// Decoded tables are rebuilt through `init(caption:rowCount:columnCount:cells:)` so the owner
    /// grid is always present; the encoded format is unchanged.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            caption: try container.decodeIfPresent(String.self, forKey: .caption),
            rowCount: try container.decode(Int.self, forKey: .rowCount),
            columnCount: try container.decode(Int.self, forKey: .columnCount),
            cells: try container.decode([TrainingPlanCell].self, forKey: .cells)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case caption, rowCount, columnCount, cells
    }

    /// Equality and hashing only look at the stored data; the grid is derived from it.
    public static func == (lhs: TrainingPlanTable, rhs: TrainingPlanTable) -> Bool {
        lhs.caption == rhs.caption && lhs.rowCount == rhs.rowCount
            && lhs.columnCount == rhs.columnCount && lhs.cells == rhs.cells
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(caption)
        hasher.combine(rowCount)
        hasher.combine(columnCount)
        hasher.combine(cells)
    }

    public func cell(atRow row: Int, column: Int) -> TrainingPlanCell? {
        guard row >= 0, row < rowCount, column >= 0, column < columnCount else { return nil }
        guard let ownerGrid else { return linearCell(atRow: row, column: column) }
        let owner = ownerGrid[row * columnCount + column]
        return owner < 0 ? nil : cells[Int(owner)]
    }

    /// Every cell covering `row`, indexed by column: `cells(inRow: row)[column]` is the cell that
    /// covers that column, or `nil` for a gap. One call per row is enough to lay a row out.
    public func cells(inRow row: Int) -> [TrainingPlanCell?] {
        guard row >= 0, row < rowCount, columnCount > 0 else { return [] }
        guard let ownerGrid else {
            return (0..<columnCount).map { linearCell(atRow: row, column: $0) }
        }
        let base = row * columnCount
        return (0..<columnCount).map { column in
            let owner = ownerGrid[base + column]
            return owner < 0 ? nil : cells[Int(owner)]
        }
    }

    public var text: String {
        var lines: [String] = []
        if let caption, !caption.isEmpty { lines.append(caption) }
        for row in 0..<max(0, rowCount) {
            let values = (0..<max(0, columnCount)).map { column in
                guard let cell = cell(atRow: row, column: column),
                      cell.row == row, cell.column == column else { return "" }
                return cell.text.replacingOccurrences(of: "\n", with: " ")
            }
            lines.append(values.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Lookup

    /// Original lookup, kept for tables that are not indexed.
    private func linearCell(atRow row: Int, column: Int) -> TrainingPlanCell? {
        cells.first {
            row >= $0.row && row - $0.row < $0.rowSpan &&
                column >= $0.column && column - $0.column < $0.columnSpan
        }
    }

    private static func makeOwnerGrid(rowCount: Int, columnCount: Int, cells: [TrainingPlanCell]) -> [Int32]? {
        guard rowCount > 0, columnCount > 0, cells.count <= Int(Int32.max) else { return nil }
        let (area, overflowed) = rowCount.multipliedReportingOverflow(by: columnCount)
        guard !overflowed, area <= maximumIndexedArea else { return nil }
        var grid = [Int32](repeating: -1, count: area)
        for (index, cell) in cells.enumerated() {
            // A non-positive span covers nothing, exactly like the linear predicate.
            guard cell.rowSpan > 0, cell.columnSpan > 0 else { continue }
            let firstRow = max(0, cell.row)
            let rowEnd = cell.row.addingReportingOverflow(cell.rowSpan)
            let lastRow = rowEnd.overflow ? rowCount : min(rowCount, rowEnd.partialValue)
            let firstColumn = max(0, cell.column)
            let columnEnd = cell.column.addingReportingOverflow(cell.columnSpan)
            let lastColumn = columnEnd.overflow ? columnCount : min(columnCount, columnEnd.partialValue)
            guard firstRow < lastRow, firstColumn < lastColumn else { continue }
            // First writer wins so an overlapping table resolves like `cells.first { … }`.
            for row in firstRow..<lastRow {
                let base = row * columnCount
                for column in firstColumn..<lastColumn where grid[base + column] < 0 {
                    grid[base + column] = Int32(index)
                }
            }
        }
        return grid
    }
}

public struct TrainingPlanCell: Codable, Hashable, Sendable {
    public let row: Int
    public let column: Int
    public let rowSpan: Int
    public let columnSpan: Int
    public let isHeader: Bool
    public let blocks: [TrainingPlanBlock]

    public init(
        row: Int,
        column: Int,
        rowSpan: Int = 1,
        columnSpan: Int = 1,
        isHeader: Bool = false,
        blocks: [TrainingPlanBlock]
    ) {
        self.row = row
        self.column = column
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
        self.isHeader = isHeader
        self.blocks = blocks
    }

    public var text: String {
        blocks.map(\.text).joined(separator: "\n\n")
    }
}
