import Foundation
import Testing
@testable import WUSTFoundation

struct TeachingEvaluationTests {
    private let query = "pj0502id=batch&pj01id=theory&jx0404id=class&jg0101id=teacher&jx02id=course&xnxq01id=term"
    private func table(_ headers: String, _ values: String) -> String {
        let columns = headers.split(separator: "|").map { "<th>\($0)</th>" }.joined()
        let cells = values.split(separator: "|").map { "<td>\($0)</td>" }.joined()
        return "<table><tr>\(columns)</tr><tr>\(cells)</tr></table>"
    }

    @Test func batchLinkAndErrors() throws {
        let html = table("序号|学年学期|评价分类|评价批次|开始时间|结束时间|操作",
            "1|term|学生评价|期末|12-01|12-10|<!--<a href='/jsxsd/xspj/xspj_list.do?wrong'>分类</a>--><a href='/jsxsd/xspj/xspj_list.do?pj0502id=batch'>进入评价</a>")
        let empty = table("序号|学年学期|评价分类|评价批次|开始时间|结束时间|操作", "未查询到数据！")
        #expect(try EvaluationPage.batches(empty).isEmpty)
        #expect(throws: TeachingEvaluationError.invalidPage) {
            try EvaluationPage.batches(empty.replacingOccurrences(of: "未查询到数据", with: "系统异常"))
        }
        let batch = try #require(EvaluationPage.batches(html).first)
        #expect(batch.listURL?.query == "pj0502id=batch")
        #expect(throws: TeachingEvaluationError.unavailable) {
            try EvaluationPage.batches("404 error Request Page Not Found!")
        }
        #expect(throws: TeachingEvaluationError.invalidPage) { try EvaluationPage.batches("<html></html>") }
    }

    private func course(submitted: String = "否") throws -> TeachingEvaluationCourse {
        let html = table("序号|课程编号|课程名称|授课教师|评教类别|总评分|已评|是否提交|操作",
            """
            1|01|测试课程|教师|理论课评价|23|是|\(submitted)|<a href="javascript:JsMod('/jsxsd/xspj/xspj_edit.do?\(query)',1000,700)">评价</a>
            """)
        return try #require(EvaluationPage.courses(html, scope: EvaluationSession(URLSession.shared)).first)
    }

    @Test func sessionReplacement() {
        let first = URLSession(configuration: .ephemeral)
        let replacement = URLSession(configuration: .ephemeral)
        defer {
            first.invalidateAndCancel()
            replacement.invalidateAndCancel()
        }
        let scope = EvaluationSession(first)
        #expect(scope.matches(first))
        #expect(!scope.matches(replacement))
    }

    @Test func separateStatus() throws {
        let draft = try course()
        #expect(draft.isEvaluated && !draft.isSubmitted)
        #expect(draft.editURL?.query == query)
        #expect(try course(submitted: "是").editURL == nil)
        #expect(throws: TeachingEvaluationError.invalidPage) { try course(submitted: "未知") }
    }

    private func questionnaire() throws -> TeachingEvaluationForm {
        let fields = query.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=")
            return "<input type=hidden name='\(parts[0])' value='\(parts[1])'>"
        }.joined()
        let html = """
        <form id=Form1 action="/jsxsd/xspj/xspj_save.do">
        \(fields)<input type=hidden name=issubmit value=0>
        <table id=table1>
        <tr><td>内容<input type=hidden name=pj06xh value=A></td><td>16</td><td><input type=text name=sjfz_A value=12></td></tr>
        <tr><td>方法<input type=hidden name=pj06xh value=B></td><td>12</td><td><input type=text name=sjfz_B></td></tr>
        <tr><td><input type=hidden name=pj03id value=C>意见</td><td><textarea name=jynr>原文</textarea></td></tr>
        </table><input id=bc type=button><input id=tj type=button></form>
        """
        return try EvaluationPage.form(html, course: course())
    }

    @Test func encodedAnswers() throws {
        let form = try questionnaire()
        #expect(form.criteria.map(\.score) == [12, nil])
        #expect(form.comment == "原文")
        for submit in [false, true] {
            let body = try form.body(scores: ["A": 12.25, "B": 10], comment: "建议 + &", submit: submit)
            let encoded = String(decoding: body, as: UTF8.self)
            #expect(encoded.contains("%2B"))
            let items = try #require(URLComponents(string: "?" + encoded)?.queryItems)
            func values(_ key: String) -> [String] { items.filter { $0.name == key }.compactMap(\.value) }
            #expect(values("pj06xh") == ["A","B"])
            #expect(values("issubmit") == [submit ? "1" : "0"])
            #expect(values("sjfz_A") == ["12.25"])
            #expect(values("jynr") == ["建议 + &"])
        }
    }

    @Test func validationAndReceipt() throws {
        let form = try questionnaire()
        let invalid: [[String: Decimal]] = [["A": 1], ["A": 17,"B": 1], ["A": 1,"B": -1], ["A": 1,"B": 1.125]]
        for scores in invalid {
            #expect(throws: TeachingEvaluationError.invalidAnswers) {
                try form.body(scores: scores, comment: "", submit: true)
            }
        }
        try EvaluationPage.checkReceipt("<script>alert('保存成功！')</script>", submit: false)
        #expect(throws: TeachingEvaluationError.writeUnconfirmed) {
            try EvaluationPage.checkReceipt("alert('保存成功')", submit: true)
        }
    }
}
