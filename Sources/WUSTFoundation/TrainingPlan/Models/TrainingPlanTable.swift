import Foundation

/// 包含跨行、跨列单元格的培养方案表格。
public struct TrainingPlanTable: Codable, Hashable, Sendable {
    /// 内容的说明文字。
    public let caption: String?
    /// 表格展开后的行数。
    public let rowCount: Int
    /// 表格展开后的列数。
    public let columnCount: Int
    /// 当前行中的单元格。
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

    /// 使用表题、表格尺寸和带跨度的单元格还原表格。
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

    /// 按表格的尺寸、内容及其他参与相等性比较的字段计算哈希值。
    public func hash(into hasher: inout Hasher) {
        hasher.combine(caption)
        hasher.combine(rowCount)
        hasher.combine(columnCount)
        hasher.combine(cells)
    }

    /// 按从零开始的行列下标查找单元格。跨行或跨列时返回覆盖该位置的原单元格。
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

    /// 提取后的纯文本。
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

/// 培养方案单元格的起始位置、跨度和内容。
public struct TrainingPlanCell: Codable, Hashable, Sendable {
    /// 所在行的位置。
    public let row: Int
    /// 所在列的位置。
    public let column: Int
    /// 单元格占用的行数。
    public let rowSpan: Int
    /// 该单元格占用的列数。
    public let columnSpan: Int
    /// 单元格是否为表头。
    public let isHeader: Bool
    /// 按原文顺序排列的内容块。
    public let blocks: [TrainingPlanBlock]

    /// 指定单元格起始行列、跨度、表头标记和内部内容。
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

    /// 提取后的纯文本。
    public var text: String {
        blocks.map(\.text).joined(separator: "\n\n")
    }
}
