import Foundation
import SwiftSoup

public struct TrainingPlanParser: Sendable {
    public init() {}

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
        guard ["课程编号", "课程名称", "学分", "开设学期"].allSatisfy(headers.contains) else {
            throw TrainingPlanError.invalidTableStructure
        }
        let nodes = root.getChildNodes().filter { $0 !== caption }
        let blocks = try TrainingPlanContentParser().parse(nodes, depth: 0)
        guard !blocks.isEmpty else { throw TrainingPlanError.planNotFound }
        return TrainingPlan(title: title, blocks: blocks)
    }
}
