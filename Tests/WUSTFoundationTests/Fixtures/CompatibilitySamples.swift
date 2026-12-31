@testable import WUSTFoundation

// Synthetic only. No captured responses, credentials, identifiers or live URLs.
enum CompatibilitySamples {
    static let invalidState = #"{"code":0,"data":{"goodsPage":1,"items":[{"goodsId":1,"goodsName":"sample","deviceWorkStatus":"sentinel"}]}}"#
    static let header = """
    <table id="dataList"><thead><tr><th rowspan="2">学年　学期</th><th colspan="2">课程</th>
    <th rowspan="2">成绩</th><th rowspan="2">备注</th></tr>
    <tr><th>课程名称</th><th>课程编号</th></tr></thead><tbody>
    """
    static func grades(_ rows: String) -> String { header + rows + "</tbody></table>" }

    static let unexpectedPages: [(String, WUSTFailureReason)] = [
        ("<form id=\"pwdFromId\"></form>", .loginPage), ("<html>系统维护中</html>", .maintenance),
        ("<html>网关验证</html>", .gateway), ("<html>服务器异常</html>", .http(500)),
        ("<h1>Other</h1>", .unexpectedContent), (" \r\n", .empty)
    ]
}

enum TimetableHTML {
    static let term = AcademicTerm(id: "sample-term", name: "示例学期")
    static let weekdays = ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"]

    static func course(
        name: String = "示例课程",
        time: String = "1-2,4(周)[01-02节]",
        location: String? = "示例教室"
    ) -> String {
        let place = location.map { "<font title='教室'>\($0)</font>" } ?? ""
        return "\(name)<br><font title='周次(节次)'>\(time)</font>\(place)"
    }

    static func page(cells: [String], weekdays: [String] = TimetableHTML.weekdays) -> String {
        let headers = weekdays.map { "<th>\($0)</th>" }.joined()
        let contents = cells.map {
            "<td><div class='kbcontent'>\($0)</div><div class='kbcontent sykb2'>隐藏的简化课表副本</div></td>"
        }.joined()
        return "<table id='kbtable'><tbody><tr><th></th>\(headers)</tr><tr><th>第一大节</th>\(contents)</tr><tr><th>备注</th><td colspan='7'>示例备注</td></tr></tbody></table>"
    }

    static func parse(_ cells: [String]) throws -> Timetable {
        try TimetableParser().parse(from: page(cells: cells), term: term, maxWeek: 30, maxSection: 12)
    }
}

extension CompatibilitySamples {
    static func pendingTask(id: Any, deadline: Any) -> [String: Any] {
        ["TaskName": "sample", "TaskTypeName": "exercise", "TaskHref": "open(12)",
         "TaskID": id, "EndDateStr": deadline]
    }
}

extension CompatibilitySamples {
    static func notices(_ links: String) -> String {
        """
        <ul><li><a href="/info/1000/123.htm">示例</a><time>2026-01-02</time></li></ul>
        <nav aria-label="分页"><span aria-current="page">1</span>\(links)</nav>
        """
    }
}
