import Foundation
import SwiftSoup
import Testing
@testable import WUSTFoundation

struct EducgTests {
    @Test func homeCards() throws {
        let doc = try SwiftSoup.parse("""
        <nav>切换课程</nav>
        <div><span>作业</span><h5>实验五-课后练习（实验报告）</h5>
        <p>作业时间：2026-12-11 08:00:00 - 2026-12-22 12:00:00</p>
        <div>5天后截止<a href="/assignment/index.jsp?assignID=123">进入作业</a></div></div>
        <div>作业 旧作业 作业时间：2026-12-01 08:00:00 - 2026-12-11 08:00:00
        <a href="?assignID=456">进入作业</a></div>
        """)
        let tasks = try EducgHome.parse(doc, now: #require(ISO8601DateFormatter().date(from: "2026-12-16T00:00:00Z")))
        #expect(tasks.map(\.title) == ["实验五-课后练习（实验报告）"])
        #expect(tasks.first?.deadline == ISO8601DateFormatter().date(from: "2026-12-22T04:00:00Z"))
    }
}
