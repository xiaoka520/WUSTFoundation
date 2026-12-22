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
    @Test func dynamicPanelsAreScopedDeduplicatedAndSorted() async throws {
        let doc = try SwiftSoup.parse("""
        <div id="activeAssignsDIV"></div><div id="activeEXPsDIV"></div>
        <div id="bulltinList"></div>
        <script>
        $("#activeAssignsDIV").load("assignment/mainActiveAssigns.jsp", function() {});
        $('#activeAssignsDIV').load('/assignment/mainActiveAssigns.jsp');
        $("#activeEXPsDIV").load("exp/mainActiveEXPs.jsp");
        $("#activePersonalDIV").load("assignment/mainActivePersonal.jsp");
        $("#bulltinList").load("bulletin/index.jsp");
        </script>
        """)
        #expect(try EducgHome.paths(in: doc) == ["assignment/mainActiveAssigns.jsp", "exp/mainActiveEXPs.jsp"])
        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-16T13:00:00Z"))
        let tasks = try await EducgHome.tasks(in: doc, now: date) { path, now in
            var html = """
            <div><div><span>作业</span><p>实验报告</p></div>
            <div>作业时间：2026-12-11 08:00:00 - 2026-12-22 12:00:00</div>
            <a href="assignment/index.jsp?assignID=123">进入作业</a></div>
            """
            if path == "exp/mainActiveEXPs.jsp" {
                html += """
                <div>云实验 练习 云实验时间：2026-12-17 08:00:00 - 2026-12-20 12:00:00
                <a href="exp/index.jsp">进入实验</a></div>
                """
            }
            return try EducgHome.parse(SwiftSoup.parse(html), now: now)
        }
        #expect(tasks.map(\.title) == ["练习", "实验报告"])
        #expect(tasks.last?.id == "assignment-123")
    }

    @Test func failedPanelCannotPublishAPartialList() async throws {
        let doc = try SwiftSoup.parse("""
        <div id="activeAssignsDIV"></div><div id="activeEXPsDIV"></div>
        <script>
        $("#activeAssignsDIV").load("assignment/mainActiveAssigns.jsp");
        $("#activeEXPsDIV").load("exp/mainActiveEXPs.jsp");
        </script>
        """)
        await #expect(throws: EducgError.self) {
            try await EducgHome.tasks(in: doc, now: .now) { path, _ in
                if path.hasPrefix("assignment/") { throw EducgError.requestFailed }
                return []
            }
        }
    }

    @Test func unexpectedPanelURLIsRejected() throws {
        let doc = try SwiftSoup.parse("""
        <div id="activeAssignsDIV"></div>
        <script>$("#activeAssignsDIV").load("https://example.org/assignments");</script>
        """)
        #expect(throws: EducgError.self) { try EducgHome.paths(in: doc) }
    }

    @Test func independentLoginForm() throws {
        let form = try EducgLoginForm(html: """
        <script>window.CG_LOGIN_KEY = "000102030405060708090a0b0c0d0e0f";
        window.CG_LOGIN_TICKET = "a+b=";</script>
        <form name="loginForm" action="/login/loginproc.jsp">
        <input name="IndexStyle" value="1"><input name="stid"><input name="pwd">
        <input name="captchaCode"><img src="/cgjiaoyan"></form>
        """)
        #expect(form.requiresCaptcha)
        #expect(throws: EducgLoginError.self) { try form.request(account: "demo", password: "demo", code: "") }
        let request = try form.request(account: "demo&1", password: "demo+pass", code: "AbC")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body == "IndexStyle=1&stid=demo%261&pwd=JDmIhdwYnsNGLyvFWZwxUw%3D%3D&captchaCode=AbC&loginTicket=a%2Bb%3D")
    }

    @Test func studentFormAdaptsToTheChallengeIssuedByTheServer() throws {
        let html = """
        <script>window.CG_LOGIN_KEY = "000102030405060708090a0b0c0d0e0f";
        window.CG_LOGIN_TICKET = "test";</script>
        <form name="loginForm" action="/login/loginproc.jsp" method="post" onsubmit="return cgStuLoginSubmit();">
        <input name="IndexStyle" value="1"><input name="stid"><input name="pwd" type="password">
        <button type="submit" id="cgstuloginbtn">登录</button></form>
        """
        let plain = try EducgLoginForm(html: html)
        #expect(!plain.requiresCaptcha)
        let request = try plain.request(account: "demo", password: "demo", code: "")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(!body.contains("captchaCode"))
        #expect(body.hasSuffix("&loginTicket=test"))
        for partial in ["<input name=captchaCode>", "<img src=/cgjiaoyan>", "<input name=otp>", "<iframe></iframe>"] {
            #expect(throws: EducgError.self) {
                try EducgLoginForm(html: html.replacingOccurrences(of: "</form>", with: partial + "</form>"))
            }
        }
        #expect(throws: EducgError.self) {
            try EducgLoginForm(html: html.replacingOccurrences(of: "cgStuLoginSubmit", with: "unknown"))
        }
    }
}
