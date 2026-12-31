import Testing
@testable import WUSTFoundation

struct TeachingCompatibilityTests {
    @Test func groupedGradesKeepRetakesAndSpecialScores() throws {
        let scores = ["缓考", "缺考", "免修", "优秀", "通过", "0"]
        let rows = scores.enumerated().map { index, score in
            let term = index == 0 ? "<td rowspan='0'>T</td>" : ""
            return "<tr>\(term)<td>实习&amp;设计</td><td>C</td><td>\(score)</td><td></td></tr>"
        }.joined()
        let html = CompatibilitySamples.grades(rows)
        let result = try GradeParser().parse(from: html, query: .init(termID: "T", courseName: "实习"))
        #expect(result.records.map(\.score) == scores)
        #expect(result.records.allSatisfy { $0.courseName == "实习&设计" && $0.courseID == "C" })
        #expect(throws: GradeError.selectionNotReflected) {
            try GradeParser().parseCore(from: html, query: .init(courseName: "其他"))
        }
    }

    @Test func explicitEmptyAndAmbiguousResults() throws {
        let html = CompatibilitySamples.grades("<tr><td colspan='5'>未查询到数据</td></tr>")
        #expect(try GradeParser().parse(from: html).records.isEmpty)
        for bad in [html + html, CompatibilitySamples.grades(""),
                    CompatibilitySamples.grades("<tr><td>T</td><td colspan='2'>C</td><td>90</td><td></td></tr>"),
                    html.replacingOccurrences(of: "备注", with: "开课学期")] {
            #expect(throws: GradeError.invalidTableStructure) { try GradeParser().parseCore(from: bad) }
        }
    }
}

extension TeachingCompatibilityTests {
    @Test func examSourcesAndPartialPages() throws {
        func table(_ extra: [String]) -> String {
            let columns = ["开课学期", "课程编号", "课程名称", "周次", "星期", "节次", "时间", "座位号", "场地", "校区"] + extra
            let header = columns.map { "<th>\($0)</th>" }.joined()
            return "<table id='dataList'><tr>\(header)</tr><tr><td colspan='\(columns.count)'>未查询到数据</td></tr></table>"
        }
        let page = table(["考试场次"]) + table([])
        let query = ExamQuery(termID: "T")
        let result = try ExamParser().parse(from: page + "<button disabled>下一页</button>", query: query)
        #expect(result.lists.count == 2 && result.arrangements.isEmpty)
        for marker in ["第１／２页", "<a rel='next'>›</a>", "<button>下 一 页</button>", "<nav class=pagination><a href=next>２</a></nav>"] {
            #expect(throws: ExamError.unsupportedPagination) {
                try ExamParser().parseCore(from: page + marker, query: query)
            }
        }
    }
}

extension TeachingCompatibilityTests {
    @Test func multiplePlansKeepDocumentOrderAndNestedCourseTables() throws {
        func plan(_ name: String) -> String {
            """
            <table id='dataList'><caption>\(name)</caption><tr><td><table id='mxh'>
            <tr><th>课程　编号</th><th>课程名称</th><th>学分</th><th>开设学期</th></tr>
            <tr><td rowspan='2'>C</td><td>毕业设计</td><td>6</td><td>8</td></tr>
            <tr><td colspan='3'>实习</td></tr></table></td></tr></table>
            """
        }
        let page = plan("原专业") + plan("新专业")
        let plans = try TrainingPlanParser().parseAll(from: page)
        #expect(plans.map(\.title) == ["原专业", "新专业"])
        #expect(plans.allSatisfy { $0.text.contains("毕业设计") && $0.text.contains("实习") })
        #expect(throws: TrainingPlanError.invalidTableStructure) { try TrainingPlanParser().parseCore(from: page) }
    }
}

extension TeachingCompatibilityTests {
    @Test func studentCardReadsLabelsInsteadOfPhysicalPositions() throws {
        let html = """
        <table id=xjkpTable><tr><td>学　号:001</td><td>班级：A</td><td>专业：B</td><td>院系：C</td></tr>
        <tr><td>性别</td><td>示例</td><td>姓&nbsp;名</td><td>样例</td></tr>
        <tr><td>姓名</td><td>家庭成员</td></tr>
        <tr><td>身份证号码</td><td>sample</td><td>籍贯</td><td>示例</td></tr>
        <tr><td>民族</td><td>示例</td><td>出生日期</td><td>2000-01-01</td></tr></table>
        """
        let card = try StudentInfoParser().parse(from: html)
        #expect(card.studentID == "001" && card.name == "样例" && card.idNumber == "sample")
        #expect(throws: StudentInfoParserError.self) {
            try StudentInfoParser().parseCore(from: html.replacingOccurrences(of: "家庭成员", with: "性别"))
        }
    }

    @Test func emptyGradesStillValidateEchoedFilters() throws {
        let page = CompatibilitySamples.grades("<tr><td colspan='5'>未查询到数据</td></tr>")
        let parser = GradeParser()
        #expect(throws: GradeError.selectionNotReflected) {
            try parser.parseCore(from: page + "<select name=kcxz><option selected value=bad>其他</option></select>", query: GradeQuery(courseNatureID: "ok"))
        }
        #expect(throws: GradeError.unsupportedPagination) {
            try parser.parseCore(from: page + "<input type=button value='下 一 页'>")
        }
    }
}
