import Foundation

/// 按页面顺序保留标题、正文和表格的培养方案。
public struct TrainingPlan: Codable, Hashable, Sendable {
    /// 条目的展示标题。
    public let title: String
    /// 按原文顺序排列的内容块。
    public let blocks: [TrainingPlanBlock]

    /// 将标题和按原始文档顺序排列的内容组合为培养方案。
    public init(title: String, blocks: [TrainingPlanBlock]) {
        self.title = title
        self.blocks = blocks
    }

    /// 提取后的纯文本。
    public var text: String {
        ([title] + blocks.map(\.text)).joined(separator: "\n\n")
    }
}

/// 培养方案中的段落或表格内容。
public indirect enum TrainingPlanBlock: Codable, Hashable, Sendable {
    /// 正文段落。
    case paragraph(text: String)
    /// 表格内容。
    case table(value: TrainingPlanTable)

    /// 提取后的纯文本。
    public var text: String {
        switch self {
        case .paragraph(let text): return text
        case .table(let table): return table.text
        }
    }
}
