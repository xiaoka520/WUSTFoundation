import Foundation
import SwiftSoup

/// 教学评价表单、会话或提交确认失败。
public enum TeachingEvaluationError: LocalizedError, Equatable {
    /// 请先登录教务系统。
    case authenticationRequired
    /// 无法识别评教页面。
    case invalidPage
    /// 评教暂不可用。
    case unavailable
    /// 请检查评教选项。
    case invalidAnswers
    /// 评教会话已失效。
    case staleSession
    /// 响应状态码不符合接口约定。
    case httpStatus(Int)
    /// 提交结果未确认，请先查看评教记录。
    case writeUnconfirmed
    /// 供调用方展示的本地化错误说明。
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

/// 评教批次、期限和可选的课程列表入口。
public struct TeachingEvaluationBatch: Sendable {
    /// 该记录所属的学期。
    public let term: String
    /// 服务端类别。
    public let category: String
    /// 供界面展示的名称。
    public let name: String
    /// 评教批次开始日期原文。
    public let startDate: String
    /// 评教批次结束日期原文。
    public let endDate: String
    /// 对应列表页的地址。
    public let listURL: URL?
}

// An old form must never be sent through a replacement transport, even if its address is reused.
final class EvaluationSession: Sendable {
    private let transport: @Sendable (URLSession) -> Bool
    init(_ transport: URLSession) { self.transport = { [weak transport] in $0 === transport } }
    func matches(_ session: URLSession) -> Bool { transport(session) }
}

/// 评教课程及其独立的评分、提交状态。
public struct TeachingEvaluationCourse: Sendable {
    /// 待评课程代码。
    public let code: String
    /// 供界面展示的名称。
    public let name: String
    /// 授课教师。
    public let teacher: String
    /// 服务端类别。
    public let category: String
    /// 评教总分原文。
    public let totalScore: String
    /// 该课程是否已有评价。
    public let isEvaluated: Bool
    /// 评教结果是否已正式提交。
    public let isSubmitted: Bool
    /// 进入当前评价表单的地址。
    public let editURL: URL?
    let scope: EvaluationSession
}

/// 与当前会话绑定的评分项目、评语及允许执行的操作。
public struct TeachingEvaluationForm: Sendable {
    /// 评教评分项，包含项目标识、分值上限和已有分数。
    public struct Criterion: Sendable {
        /// 当前资源在所属业务范围内的标识。
        public let id: String
        /// 该项的评分说明。
        public let prompt: String
        /// 该项允许的最高分。
        public let maximum: Decimal
        /// 当前评分项的分值。
        public let score: Decimal?
    }

    /// 该记录所属的课程。
    public let course: TeachingEvaluationCourse
    /// 本次评价所用的评分标准。
    public let criteria: [Criterion]
    /// 填写评语时的提示。
    public let commentPrompt: String
    /// 已填写的评语。
    public let comment: String
    /// 评教表单是否允许暂存。
    public let canSave: Bool
    /// 评教表单是否允许正式提交。
    public let canSubmit: Bool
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
        var result: URL?
        for anchor in try operation.select("a[href]") {
            let href = try anchor.attr("href")
            let target = href.hasPrefix("javascript:JsMod('") ? String(href.dropFirst("javascript:JsMod('".count).prefix { $0 != "'" }) : href
            guard target.hasPrefix(path + "?"), let url = URL(string: target, relativeTo: base)?.absoluteURL,
                  url.path == path else { continue }
            guard result == nil || result == url else { throw invalid }
            result = url
        }
        return result
    }

    static func rows(_ html: String, headers: [String]) throws -> [[Element]] {
        let doc = try SwiftSoup.parse(html)
        if try doc.text().contains("404 error Request Page Not Found") { throw TeachingEvaluationError.unavailable }
        try TeachingResultTable.checkPagination(doc, unsupported: invalid)
        var result: [[Element]]?
        let aliases = ["开课学期": "学年学期"]
        for table in try doc.select("table") {
            let labels = try table.select("th").compactMap { cell -> String? in
                var parent = cell.parent()
                while let current = parent, current.tagName() != "table" { parent = current.parent() }
                guard parent === table else { return nil }
                let key = try cell.text().filter { !$0.isWhitespace }
                return aliases[key] ?? key
            }
            guard Set(headers).isSubset(of: Set(labels)) else { continue }
            guard result == nil else { throw invalid }
            let grid = try TeachingResultTable(table, aliases: aliases, invalid: invalid, evaluation: true)
            let indices = try headers.map { header in
                guard let index = grid.columns.firstIndex(of: header) else { throw invalid }
                return index
            }
            result = grid.elements.map { row in indices.map { row[$0] } }
        }
        guard let result else { throw invalid }
        return result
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
        let forms = try doc.select("form#Form1").array()
        guard forms.count == 1, let form = forms.first, try form.select("#table1").size() == 1, try form.attr("action") == save.path,
              let comment = try form.select("textarea[name=jynr]").first(),
              let prompt = try form.select("input[name=pj03id]").first()?.parent()?.text(),
              let url = course.editURL else { throw invalid }
        let hidden = try form.select("input[type=hidden][name]").map {
            try URLQueryItem(name: $0.attr("name"), value: $0.attr("value"))
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for name in ["pj0502id","pj01id","jx0404id","jg0101id","jx02id","xnxq01id"] {
            let expected = query.filter { $0.name == name }
            guard expected.count == 1, expected.first?.value?.isEmpty == false,
                  hidden.filter({ $0.name == name }) == expected else { throw invalid }
        }
        var criteria = [TeachingEvaluationForm.Criterion]()
        for row in try form.select("#table1 tr") {
            let keys = try row.select("input[name=pj06xh]").array()
            guard !keys.isEmpty else { continue }
            guard keys.count == 1, let key = keys.first, try row.select("table").isEmpty() else { throw invalid }
            let id = try key.attr("value")
            let cells = row.children().array().filter { $0.tagName() == "td" }
            let inputs = try row.select("input[type=text]").array()
            guard !id.isEmpty, inputs.count == 1, let input = inputs.first,
                  try input.attr("name") == "sjfz_" + id,
                  let scoreCell = try cells.first(where: { try !$0.select("input[type=text]").isEmpty() }) else { throw invalid }
            let candidates = cells.filter { $0 !== scoreCell }
            let keyCell = try candidates.first { try !$0.select("input[name=pj06xh]").isEmpty() }
            let labels = try candidates.filter { cell in
                let text = try cell.text()
                return !text.isEmpty && JSONScalar.decimal(text) == nil
            }
            guard let promptCell = keyCell ?? (labels.count == 1 ? labels.first : nil),
                  try !promptCell.text().isEmpty else { throw invalid }
            let limits = try candidates.filter { $0 !== promptCell }.compactMap { try JSONScalar.decimal($0.text()) }
            guard limits.count == 1, let max = limits.first, max > 0 else { throw invalid }
            let value = try input.attr("value")
            let score = JSONScalar.decimal(value)
            guard value.isEmpty || score.map({ $0 >= 0 && $0 <= max && $0.exponent >= -2 }) == true else { throw invalid }
            criteria.append(try .init(id: id, prompt: promptCell.text(), maximum: max, score: score))
        }
        guard !criteria.isEmpty, Set(criteria.map(\.id)).count == criteria.count,
              criteria.count == hidden.filter({ $0.name == "pj06xh" }).count else { throw invalid }
        return try TeachingEvaluationForm(course: course, criteria: criteria, commentPrompt: prompt, comment: comment.val(),
            canSave: form.select("#bc:not([disabled])").first() != nil,
            canSubmit: form.select("#tj:not([disabled])").first() != nil, hidden: hidden)
    }
}
