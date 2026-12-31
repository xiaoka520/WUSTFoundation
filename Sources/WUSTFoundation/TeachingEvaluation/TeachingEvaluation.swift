import Foundation
import SwiftSoup

public enum TeachingEvaluationError: LocalizedError, Equatable {
    case authenticationRequired, invalidPage, unavailable, invalidAnswers, staleSession
    case httpStatus(Int)
    case writeUnconfirmed
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: "请先登录教务系统。"
        case .invalidPage: "无法识别评教页面。"
        case .unavailable: "评教暂不可用。"
        case .invalidAnswers: "请检查评教选项。"
        case .staleSession: "评教会话已失效。"
        case .httpStatus(let status): "评教请求失败（HTTP \(status)）。"
        case .writeUnconfirmed: "提交结果未确认，请先查看评教记录。"
        }
    }
}

public struct TeachingEvaluationBatch: Sendable {
    public let term, category, name, startDate, endDate: String
    public let listURL: URL?
}

// An old form must never be sent through a replacement transport, even if its address is reused.
final class EvaluationSession: Sendable {
    private let transport: @Sendable (URLSession) -> Bool
    init(_ transport: URLSession) { self.transport = { [weak transport] in $0 === transport } }
    func matches(_ session: URLSession) -> Bool { transport(session) }
}

public struct TeachingEvaluationCourse: Sendable {
    public let code, name, teacher, category, totalScore: String
    public let isEvaluated, isSubmitted: Bool
    public let editURL: URL?
    let scope: EvaluationSession
}

public struct TeachingEvaluationForm: Sendable {
    public struct Criterion: Sendable {
        public let id, prompt: String
        public let maximum: Decimal
        public let score: Decimal?
    }

    public let course: TeachingEvaluationCourse
    public let criteria: [Criterion]
    public let commentPrompt, comment: String
    public let canSave, canSubmit: Bool
    let hidden: [URLQueryItem]

    func body(scores: [String: Decimal], comment: String, submit: Bool) throws -> Data {
        guard submit ? canSubmit : canSave, scores.count == criteria.count else {
            throw TeachingEvaluationError.invalidAnswers
        }
        var fields = hidden.filter { $0.name != "issubmit" }
        fields.append(URLQueryItem(name: "issubmit", value: submit ? "1" : "0"))
        for item in criteria {
            guard let score = scores[item.id], !score.isNaN, score >= 0, score <= item.maximum,
                  score.exponent >= -2 else { throw TeachingEvaluationError.invalidAnswers }
            fields.append(URLQueryItem(name: "sjfz_" + item.id, value: NSDecimalNumber(decimal: score).stringValue))
        }
        fields.append(URLQueryItem(name: "jynr", value: comment))
        var components = URLComponents()
        components.queryItems = fields
        guard let encoded = components.percentEncodedQuery else { throw TeachingEvaluationError.invalidAnswers }
        return Data(encoded.replacingOccurrences(of: "+", with: "%2B").utf8)
    }
}

enum EvaluationPage {
    static let base = URL(string: "https://bkjx.wust.edu.cn/jsxsd/xspj/")!
    static let entry = base.appendingPathComponent("xspj_find.do")
    static let save = base.appendingPathComponent("xspj_save.do")
    static let invalid = TeachingEvaluationError.invalidPage

    static func link(_ operation: Element, page: String) throws -> URL? {
        let path = base.path + "/xspj_" + page + ".do"
        for anchor in try operation.select("a[href]") {
            let href = try anchor.attr("href")
            let target = href.hasPrefix("javascript:JsMod('") ? String(href.dropFirst("javascript:JsMod('".count).prefix { $0 != "'" }) : href
            guard target.hasPrefix(path + "?"), let url = URL(string: target, relativeTo: base)?.absoluteURL,
                  url.path == path else { continue }
            return url
        }
        return nil
    }

    static func rows(_ html: String, headers: [String]) throws -> [[Element]] {
        let doc = try SwiftSoup.parse(html)
        if try doc.text().contains("404 error Request Page Not Found") { throw TeachingEvaluationError.unavailable }
        for table in try doc.select("table") {
            guard try table.select("th").map({ try $0.text() }) == headers else { continue }
            var results = [[Element]]()
            for row in try table.select("tr") {
                let cells = try row.select("td").array()
                if cells.isEmpty { continue }
                if cells.count == 1 {
                    let message = try cells[0].text()
                    if message.contains("暂无数据") || message.contains("未查询到数据") { continue }
                }
                guard cells.count == headers.count else { throw invalid }
                results.append(cells)
            }
            return results
        }
        throw invalid
    }

    static func batches(_ html: String) throws -> [TeachingEvaluationBatch] {
        try rows(html, headers: ["序号","学年学期","评价分类","评价批次","开始时间","结束时间","操作"]).map { cells in
            try TeachingEvaluationBatch(term: cells[1].text(), category: cells[2].text(), name: cells[3].text(),
                                        startDate: cells[4].text(), endDate: cells[5].text(), listURL: link(cells[6], page: "list"))
        }
    }

    static func courses(_ html: String, scope: EvaluationSession) throws -> [TeachingEvaluationCourse] {
        func flag(_ cell: Element) throws -> Bool {
            switch try cell.text() {
            case "是": return true
            case "否": return false
            default: throw invalid
            }
        }
        return try rows(html, headers: ["序号","课程编号","课程名称","授课教师","评教类别","总评分","已评","是否提交","操作"]).map { cells in
            let submitted = try flag(cells[7])
            return try TeachingEvaluationCourse(code: cells[1].text(), name: cells[2].text(), teacher: cells[3].text(),
                category: cells[4].text(), totalScore: cells[5].text(), isEvaluated: flag(cells[6]), isSubmitted: submitted,
                editURL: submitted ? nil : link(cells[8], page: "edit"), scope: scope)
        }
    }

    static func form(_ html: String, course: TeachingEvaluationCourse) throws -> TeachingEvaluationForm {
        let doc = try SwiftSoup.parse(html)
        guard let form = try doc.select("form#Form1").first(), try form.attr("action") == save.path,
              let comment = try form.select("textarea[name=jynr]").first(),
              let prompt = try form.select("input[name=pj03id]").first()?.parent()?.text(),
              let url = course.editURL else { throw invalid }
        let hidden = try form.select("input[type=hidden][name]").map {
            try URLQueryItem(name: $0.attr("name"), value: $0.attr("value"))
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for name in ["pj0502id","pj01id","jx0404id","jg0101id","jx02id","xnxq01id"] {
            guard let item = query.first(where: { $0.name == name }), hidden.contains(item) else { throw invalid }
        }
        var criteria = [TeachingEvaluationForm.Criterion]()
        for row in try form.select("#table1 tr") {
            guard let key = try row.select("input[name=pj06xh]").first() else { continue }
            let id = try key.attr("value")
            let cells = try row.select("td").array()
            guard cells.count == 3, let max = try Decimal(string: cells[1].text()), max > 0,
                  let input = try cells[2].select("input[type=text]").first(),
                  try input.attr("name") == "sjfz_" + id else { throw invalid }
            let value = try input.attr("value")
            guard value.isEmpty || Decimal(string: value) != nil else { throw invalid }
            criteria.append(try .init(id: id, prompt: cells[0].text(), maximum: max, score: Decimal(string: value)))
        }
        guard !criteria.isEmpty, Set(criteria.map(\.id)).count == criteria.count,
              criteria.count == hidden.filter({ $0.name == "pj06xh" }).count else { throw invalid }
        return try TeachingEvaluationForm(course: course, criteria: criteria, commentPrompt: prompt, comment: comment.val(),
            canSave: form.select("#bc:not([disabled])").first() != nil,
            canSubmit: form.select("#tj:not([disabled])").first() != nil, hidden: hidden)
    }
}
