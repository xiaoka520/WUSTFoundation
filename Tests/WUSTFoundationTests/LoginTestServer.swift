import Foundation
import Testing
@testable import WUSTFoundation

final class LoginTestServer: @unchecked Sendable {
    static let shared = LoginTestServer()
    private let lock = NSLock()
    private var scenario = Scenario()

    struct Scenario {
        var offline = false
        var refusedConnections = 0
        var creditBody = CreditProgressTests.html
        var blankPageAfterTicket: String?
        var blankPageBody = ""
        var blankPageStatus = 200
        var blankPageRedirect = false
        var teachingCASStatus: Int?
        var serviceLanding: URL?
        var delay: TimeInterval = 0
        var studentInfoStatus = 200
        var studentID = "test-account"
        var academicTermIDs = ["2027-2028-1", "2026-2027-2", "2026-2027-1", "2025-2026-2", "2025-2026-1"]
        var selectedTermID: String? = "2026-2027-1"
        var avatarJSON = #"{"code":"0","datas":{"headImageIcon":null}}"#
        var avatarLoginRequired = false
        var loginLandingBody = "<form id='pwdFromId'></form>"
        var personalEntryExpired = false
        var profileImage = ""
        var courseDirectoryStatus = 200
        var codeIssueExpired = false
        var requests: [URLRequest] = []
    }

    func reset() { lock.lock(); defer { lock.unlock() }; scenario = Scenario() }
    func update(_ body: (inout Scenario) -> Void) { lock.lock(); defer { lock.unlock() }; body(&scenario) }
    func count(_ path: String) -> Int { requests().filter { $0.url?.path == path }.count }
    func requests() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return scenario.requests }

    func response(_ request: URLRequest) throws -> (HTTPURLResponse, Data, TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        scenario.requests.append(request)
        if scenario.refusedConnections > 0 {
            scenario.refusedConnections -= 1
            throw URLError(.cannotConnectToHost)
        }
        if scenario.offline { throw URLError(.notConnectedToInternet) }
        let url = request.url!
        var finalURL = url
        var status = 200
        let text: String
        switch (url.host, url.path) {
        case ("mooc2-ans.chaoxing.com", "/mooc2-ans/visit/courselistdata"):
            status = scenario.courseDirectoryStatus
            text = "暂无课程"
        case ("auth.wust.edu.cn", "/authserver/login"):
            if let landing = scenario.serviceLanding {
                finalURL = landing
                text = "service"
            } else if let casStatus = scenario.teachingCASStatus,
               url.query?.contains("bkjx.wust.edu.cn") == true {
                finalURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
                status = casStatus
                if status == 200 {
                    scenario.blankPageRedirect = false
                    if let body = scenario.blankPageAfterTicket { scenario.blankPageBody = body }
                }
                text = "teaching service"
            } else {
                text = "<form id='pwdFromId'></form>"
            }

        case ("bkjx.wust.edu.cn", "/jsxsd/xxwcqk/xxwcqk_idxOnzh.do"):
            text = scenario.creditBody
        case ("bkjx.wust.edu.cn", "/jsxsd/framework/blankPage.jsp"):
            if scenario.blankPageRedirect { finalURL = URL(string: "https://auth.wust.edu.cn/authserver/login")! }
            text = scenario.blankPageBody
            status = scenario.blankPageStatus
        case ("bkjx.wust.edu.cn", "/jsxsd/grxx/xsxx"):
            status = scenario.studentInfoStatus
            var rows = Array(repeating: Array(repeating: "synthetic", count: 5), count: 50)
            rows[2] = ["院系：示例院系", "专业：示例专业", "", "班级：示例班级", "学号：" + scenario.studentID]
            CompatibilitySamples.labelStudentCard(&rows)
            text = "<table id='xjkpTable'><tbody>" + rows.map { "<tr>" + $0.map { "<td>" + $0 + "</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>"
        case ("auth.wust.edu.cn", "/personalInfo/personalMobile/index.html"):
            if scenario.avatarLoginRequired { finalURL = URL(string: "https://auth.wust.edu.cn/authserver/login")! }
            text = scenario.avatarLoginRequired ? scenario.loginLandingBody : scenario.personalEntryExpired ? #"{"code":"2106040302"}"# : "<html>personal center</html>"
        case ("auth.wust.edu.cn", "/personalInfo/personalInfo/mobile/queryPersonalInfo"):
            text = #"{"code":"0","data":{"headImageIcon":"\#(scenario.profileImage)","accountSetting":{"userid":"\#(scenario.studentID)"},"nickName":"测试昵称","identityQrCodeH5Url":"/authserver/identityQrCode/getExIdentityQrCode.do?isCenter=true"}}"#
        case ("auth.wust.edu.cn", "/authserver/identityQrCode/getExIdentityQrCode.do"):
            text = "<script>var app={tabList:'[{&quot;wid&quot;:&quot;test-scene&quot;,&quot;sceneName&quot;:&quot;通行&quot;}]'}</script>"
        case ("auth.wust.edu.cn", "/authserver/identityQrCode/getExIdentityQrCodePhoto.htl"):
            text = scenario.codeIssueExpired ? #"{"errcode":"2106040302"}"# : #"{"errcode":"0","validTime":15,"qrCodeImageBase64":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="}"#
        case ("auth.wust.edu.cn", "/personalInfo/personCenter/index.html"):
            if scenario.avatarLoginRequired { finalURL = URL(string: "https://auth.wust.edu.cn/authserver/login")! }
            text = "<html>personal center</html>"
        case ("bkjx.wust.edu.cn", "/jsxsd/xskb/xskb_list.do"),
             ("bkjx.wust.edu.cn", "/jsxsd/xsks/xsksap_query"),
             ("bkjx.wust.edu.cn", "/jsxsd/kscj/cjcx_query"):
            let options = scenario.academicTermIDs.map { id in
                "<option value='\(id)'\(id == scenario.selectedTermID ? " selected" : "")>\(id)</option>"
            }.joined()
            if url.path.hasSuffix("/xsksap_query") {
                text = """
                <form id="ksapQueryForm" method="post" action="/jsxsd/xsks/xsksap_list">
                <select name="xnxqid">\(options)</select>
                <select name="xqlb"><option value="">全部</option></select>
                <input type="hidden" name="xqlbmc" value=""></form>
                """
            } else if url.path.hasSuffix("/cjcx_query") {
                text = """
                <form id="kscjQueryForm" method="post" action="/jsxsd/kscj/cjcx_list">
                <select name="kksj"><option value="">全部</option>\(options)</select>
                <select name="kcxz"><option value="">全部</option></select>
                <input name="kcmc" type="text"><select name="xsfs"><option value="all">全部</option></select>
                <input type="checkbox" name="sfxsbcxq" value="1"></form>
                """
            } else {
                text = "<form id='Form1' method='post'><select id='xnxq01id' name='xnxq01id'>\(options)</select></form>"
            }
        case ("auth.wust.edu.cn", "/personalInfo/UserData/user/queryUserData"):
            text = scenario.avatarJSON
        default: throw URLError(.unsupportedURL)
        }
        let headers = url.path.hasSuffix("/queryUserData") ? ["Content-Type": "application/json"] : nil
        return (HTTPURLResponse(url: finalURL, statusCode: status, httpVersion: nil, headerFields: headers)!, Data(text.utf8), scenario.delay)
    }
}

final class LoginTestURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (response, data, delay) = try LoginTestServer.shared.response(request)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

func testClient(username: String = "test-account") throws -> WUSTLoginClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [LoginTestURLProtocol.self]
    return try WUSTLoginClient(username: username, sessionConfiguration: config)
}

func testUndergraduateCookie() throws -> HTTPCookie {
    try #require(HTTPCookie(properties: [.domain: "bkjx.wust.edu.cn", .path: "/jsxsd/",
                                       .name: "JSESSIONID", .value: "synthetic-session", .secure: "TRUE"]))
}

func isAuthenticated(_ result: WUSTLoginResult) -> Bool {
    if case .authenticated = result { return true }
    return false
}

func waitUntil(_ predicate: @escaping () async -> Bool) async throws {
    for _ in 0..<300 {
        if await predicate() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw URLError(.timedOut)
}
