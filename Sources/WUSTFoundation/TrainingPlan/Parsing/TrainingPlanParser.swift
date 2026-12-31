import Foundation
import SwiftSoup

/// 按文档顺序解析培养方案和嵌套表格。
public struct TrainingPlanParser: Sendable {
    /// 创建支持正文和嵌套表格的培养方案解析器。
    public init() {}

    /// 解析仅包含一份培养方案的页面。需要保留多份方案时调用 parseAll。
    public func parse(from html: String) throws -> TrainingPlan {
        do { return try parseCore(from: html) }
        catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    func parseCore(from html: String) throws -> TrainingPlan {
        let plans = try parseAllCore(from: html)
        guard plans.count == 1 else { throw TrainingPlanError.invalidTableStructure }
        return plans[0]
    }

    /// Returns every plan in document order, including previous majors.
    public func parseAll(from html: String) throws -> [TrainingPlan] {
        do { return try parseAllCore(from: html) }
        catch { throw WUSTOperation.trainingPlan.outward(error) }
    }

    func parseAllCore(from html: String) throws -> [TrainingPlan] {
        let document = try SwiftSoup.parse(html)
        try TeachingResultTable.checkPagination(document, unsupported: TrainingPlanError.invalidTableStructure)
        let roots = try document.select("[id=dataList]").array()
        guard !roots.isEmpty else { throw TrainingPlanError.planNotFound }
        return try roots.map { root in
            let tables = try root.select("table[id=mxh]").array()
            guard let courses = tables.first else { throw TrainingPlanError.planNotFound }
            guard tables.count == 1 else { throw TrainingPlanError.invalidTableStructure }
            return try readPlan(root, courses: courses)
        }
    }

    private func readPlan(_ root: Element, courses: Element) throws -> TrainingPlan {
        guard let caption = root.children().array().first(where: { $0.tagName() == "caption" }) else {
            throw TrainingPlanError.titleNotFound
        }
        let title = try caption.text().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw TrainingPlanError.titleNotFound }
        let headers = try courses.select("th").array().filter { cell in
            var node = cell.parent()
            while let current = node, current.tagName() != "table" { node = current.parent() }
            return node === courses
        }.map { try $0.text().filter { !$0.isWhitespace } }
        let normalized = headers.map { $0 == "课程编码" ? "课程编号" : $0 }
        guard ["课程编号", "课程名称", "学分", "开设学期"].allSatisfy({ key in normalized.filter { $0 == key }.count == 1 }) else {
            throw TrainingPlanError.invalidTableStructure
        }
        let nodes = root.getChildNodes().filter { $0 !== caption }
        let blocks = try TrainingPlanContentParser().parse(nodes, depth: 0)
        guard !blocks.isEmpty else { throw TrainingPlanError.planNotFound }
        return TrainingPlan(title: title, blocks: blocks)
    }
}
