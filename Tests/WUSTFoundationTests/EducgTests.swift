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
    @Test func independentLoginForm() throws {
        let form = try EducgLoginForm(html: """
        <script>window.CG_LOGIN_KEY = "000102030405060708090a0b0c0d0e0f";
        window.CG_LOGIN_TICKET = "a+b=";</script>
        <form name="loginForm" action="/login/loginproc.jsp">
        <input name="IndexStyle" value="1"><input name="stid"><input name="pwd">
        <input name="captchaCode"><img src="/cgjiaoyan"></form>
        """)
        let request = try form.request(account: "demo&1", password: "demo+pass", code: "AbC")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body == "IndexStyle=1&stid=demo%261&pwd=JDmIhdwYnsNGLyvFWZwxUw%3D%3D&captchaCode=AbC&loginTicket=a%2Bb%3D")
    }
}
