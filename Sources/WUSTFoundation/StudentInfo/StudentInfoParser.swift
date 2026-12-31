import Foundation
import SwiftSoup

/// 学籍卡表格或必需的字段标签缺失。
public enum StudentInfoParserError: Error, Equatable, LocalizedError {
    /// 未找到学籍信息表格。
    case tableNotFound
    /// 学籍页面缺少指定标签的字段。
    case fieldNotFound(String)

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .tableNotFound: "未找到学籍信息表格。"
        case .fieldNotFound(let field): "学籍信息缺少“\(field)”字段。"
        }
    }
}

/// 按教务学籍卡中的字段标签读取资料，不依赖固定行号。
public struct StudentInfoParser: Sendable {
    private struct Card {
        let rows: [[String]]

        init(_ html: String) throws {
            let document = try SwiftSoup.parse(html)
            let tables = try document.select("table[id=xjkpTable]").array()
            guard tables.count == 1, let table = tables.first else { throw StudentInfoParserError.tableNotFound }
            let grid: HTMLTableGrid
            do { grid = try HTMLTableGrid(table) }
            catch { throw StudentInfoParserError.tableNotFound }
            let grouped = Dictionary(grouping: grid.cells, by: \.row)
            rows = try grouped.keys.sorted().map { index in
                try (grouped[index] ?? []).map { cell in
                    guard try cell.element.select("table").isEmpty() else { return "" }
                    return try cell.element.text().trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        func value(_ field: String) throws -> String {
            let keys = field == "身份证编号" ? ["身份证编号", "身份证号码"] : [field]
            var matches = [String]()
            for row in rows {
                let labels = row.map { $0.filter { !$0.isWhitespace } }
                // A later family-members table has its own name column.
                if field == "姓名", !labels.contains("性别") && !labels.contains("性别：") { continue }
                for (index, cell) in row.enumerated() {
                    let pieces = cell.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "：" || $0 == ":" }
                    guard let prefix = pieces.first else { continue }
                    let label = String(prefix.filter { !$0.isWhitespace })
                    if field.hasSuffix("：") {
                        guard pieces.count == 2, label + "：" == field else { continue }
                        matches.append(pieces[1].trimmingCharacters(in: .whitespacesAndNewlines))
                    } else if keys.contains(label) {
                        if pieces.count == 2 && !pieces[1].isEmpty {
                            matches.append(pieces[1].trimmingCharacters(in: .whitespacesAndNewlines))
                        } else if index + 1 < row.count {
                            matches.append(row[index + 1])
                        } else { throw StudentInfoParserError.fieldNotFound(field) }
                    }
                }
            }
            guard matches.count == 1, let value = matches.first, !field.hasSuffix("：") || !value.isEmpty else {
                throw StudentInfoParserError.fieldNotFound(field)
            }
            return value
        }
    }

    /// 创建无状态的学籍卡解析器。
    public init() {}

    func parseStudentID(from html: String) throws -> String { try Card(html).value("学号：") }
    func parseCollege(from html: String) throws -> String { try Card(html).value("院系：") }
    func parseMajor(from html: String) throws -> String { try Card(html).value("专业：") }
    func parseClassName(from html: String) throws -> String { try Card(html).value("班级：") }
    func parseName(from html: String) throws -> String { try Card(html).value("姓名") }
    func parseSex(from html: String) throws -> String { try Card(html).value("性别") }
    func parseBirthday(from html: String) throws -> String { try Card(html).value("出生日期") }
    func parseHometown(from html: String) throws -> String { try Card(html).value("籍贯") }
    func parseNationality(from html: String) throws -> String { try Card(html).value("民族") }
    func parseIDNumber(from html: String) throws -> String { try Card(html).value("身份证编号") }

    /// 解析一张学籍卡。重复标签或无法确定的字段会导致整张卡解析失败。
    public func parse(from html: String) throws -> StudentInfo {
        do { return try parseCore(from: html) }
        catch { throw WUSTOperation.teaching.outward(error) }
    }

    func parseCore(from html: String) throws -> StudentInfo {
        let card = try Card(html)
        return try StudentInfo(
            name: card.value("姓名"), studentID: card.value("学号："),
            college: card.value("院系："), major: card.value("专业："), className: card.value("班级："),
            birthday: card.value("出生日期"), sex: card.value("性别"), nationality: card.value("民族"),
            hometown: card.value("籍贯"), idNumber: card.value("身份证编号")
        )
    }
}
