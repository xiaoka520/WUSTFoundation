import Foundation
import Testing
@testable import WUSTFoundation

@Suite(.serialized)
struct SecondClassTests {
    @Test func initializesApplicationBeforeReadingTranscript() async throws {
        SecondClassProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SecondClassProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let transcript = try await SecondClassService().fetchTranscript(using: session)
        #expect(transcript.categories.isEmpty)
        #expect(transcript.earnedCredits == 0)
        #expect(transcript.evaluation == "测试评价")
    }

    @Test func missingStudentAffairsSessionUsesOfficialEntryAndRetriesOnce() async throws {
        SecondClassProtocol.reset(requiresSSO: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SecondClassProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        _ = try await SecondClassService().fetchTranscript(using: session)
        #expect(SecondClassProtocol.calls() == ["getAppConfig.do", "index.do", "getAppConfig.do", "getCj.do", "getSzfzpj.do"])
        _ = try await SecondClassService().fetchTranscript(using: session)
        #expect(SecondClassProtocol.calls().filter { $0 == "index.do" }.count == 1)
    }

    @Test(arguments: [false, true])
    func unsuccessfulSSODoesNotLoopOrReturnEmptyGrades(_ remainsUnauthorized: Bool) async throws {
        SecondClassProtocol.reset(requiresSSO: true, remainsUnauthorized: remainsUnauthorized)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SecondClassProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        await #expect {
            try await SecondClassService().fetchTranscript(using: session)
        } throws: { ($0 as? WUSTFailure)?.code == (remainsUnauthorized ? .expired : .siteLogin) }
        #expect(SecondClassProtocol.calls().filter { $0 == "index.do" }.count == 1)
        #expect(!SecondClassProtocol.calls().contains("getCj.do"))
    }

    @Test func loginFormRenewsForStudentAffairsOnlyOnce() async throws {
        SecondClassProtocol.reset(requiresSSO: true, remainsUnauthorized: false)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SecondClassProtocol.self]
        let client = try WUSTLoginClient(username: "synthetic", sessionConfiguration: configuration, allowsIPv6: true)
        await #expect {
            try await client.fetchSecondClassTranscript { destination in
                #expect(destination == .secondClass)
                #expect(destination.serviceURL.absoluteString == "https://xg.wust.edu.cn/xsfw/sys/dektapp/*default/index.do")
                return client
            }
        } throws: { ($0 as? WUSTFailure)?.code == .siteLogin }
        #expect(SecondClassProtocol.calls().filter { $0 == "index.do" }.count == 2)
    }

    @Test func SSORedirectsOnlyPermitSchoolHTTPSNavigationWithoutBodies() {
        let policy = SecondClassSSORedirectDelegate()
        #expect(policy.permits(URLRequest(url: URL(string: "https://auth.wust.edu.cn/authserver/login?service=synthetic")!)))
        for url in ["http://auth.wust.edu.cn/login", "https://other.invalid/", "https://secret@xg.wust.edu.cn/", "https://xg.wust.edu.cn:444/"] {
            #expect(!policy.permits(URLRequest(url: URL(string: url)!)))
        }
        var request = URLRequest(url: URL(string: "https://xg.wust.edu.cn/")!)
        request.httpMethod = "POST"
        request.httpBody = Data("synthetic".utf8)
        #expect(!policy.permits(request))
    }

    @Test func loggedInClientRecoversStudentAffairsWithoutReplacingTeachingSession() async throws {
        SecondClassProtocol.reset(requiresSSO: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SecondClassProtocol.self]
        let client = try WUSTLoginClient(username: "synthetic", sessionConfiguration: configuration, allowsIPv6: true)
        _ = try await client.adoptUndergraduateWebSession([testUndergraduateCookie()])
        let result = try await client.fetchSecondClassTranscript()
        #expect(result.evaluation == "测试评价")
        #expect(isAuthenticated(try await client.ensureSession()))
        #expect(SecondClassProtocol.calls().filter { $0 == "index.do" }.count == 1)
    }

    @Test func filtersRequirementsWithoutCreditsAndUsesDisplayedElectiveScore() throws {
        let data = Data(#"""
        {"code":"0","data":{"cj":[
          {"MKDM":"arts","NR":"文化艺术","XF":"2","YXXF":1.5,
           "BXXF":0,"bxyxxf":0,"XXXF":"2","xxyxxf":9,"xxyxxfR":"1.5"},
          {"MKDM":"optional","NR":"无学分要求","XF":0,"YXXF":0,
           "BXXF":"0.0","bxyxxf":0,"XXXF":0,"xxyxxfR":0},
          {"MKDM":"service","NR":"社会实践","XF":3,"YXXF":"0",
           "BXXF":1,"bxyxxf":"0","XXXF":2,"xxyxxfR":0}
        ]}}
        """#.utf8)
        let grades = try JSONDecoder().decode(SecondClassResponse<SecondClassGrades>.self, from: data).data
        let categories = grades.cj.compactMap(\.category)
        #expect(categories.count == 2)
        let arts = try #require(categories.first)
        #expect(arts.requirements.count == 1)
        #expect(arts.requirements[0].kind == .elective)
        #expect(arts.requirements[0].earnedCredits == Decimal(string: "1.5"))
        #expect(arts.requirements[0].remainingCredits == Decimal(string: "0.5"))
        #expect(!arts.requirements[0].isCompleted)
        #expect(categories[1].requirements.count == 2)
        #expect(categories[1].requirements.allSatisfy { $0.earnedCredits == 0 })
    }

    @Test func businessFailureDoesNotBecomeEmptyTranscript() {
        let data = Data(#"{"code":"403","data":null}"#.utf8)
        #expect(throws: SecondClassError.rejected("403")) {
            try JSONDecoder().decode(SecondClassResponse<SecondClassGrades>.self, from: data)
        }
    }

    @Test(arguments: [#""unknown""#, "-1", "true", "null", #""NaN""#])
    func rejectsInvalidCredits(_ value: String) {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(SecondClassNumber.self, from: Data(value.utf8))
        }
    }
}

private final class SecondClassProtocol: URLProtocol, @unchecked Sendable {
    private static let state = ApplicationState()

    static func reset(requiresSSO: Bool = false, remainsUnauthorized: Bool? = nil) {
        state.reset(requiresSSO: requiresSSO, remainsUnauthorized: remainsUnauthorized)
    }
    static func calls() -> [String] { state.calls() }

    override class func canInit(with request: URLRequest) -> Bool { ["xg.wust.edu.cn", "bkjx.wust.edu.cn"].contains(request.url?.host ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let (status, body) = Self.state.response(for: request)
        let finalURL = body == "login-required" ? URL(string: "https://auth.wust.edu.cn/authserver/login")! : url
        let headers = ["Content-Type": "application/json"]
        let response = HTTPURLResponse(url: finalURL, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let content = body == "login-required" ? "<form id='pwdFromId'></form>" : body
        client?.urlProtocol(self, didLoad: Data(content.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private final class ApplicationState: @unchecked Sendable {
        private let lock = NSLock()
        private var initialized = false

        private var requiresSSO = false
        private var remainsUnauthorized: Bool?
        private var requested: [String] = []

        func calls() -> [String] { lock.lock(); defer { lock.unlock() }; return requested }

        func reset(requiresSSO: Bool, remainsUnauthorized: Bool?) {
            lock.lock()
            defer { lock.unlock() }
            initialized = false
            self.requiresSSO = requiresSSO
            self.remainsUnauthorized = remainsUnauthorized
            requested = []
        }

        func response(for request: URLRequest) -> (Int, String) {
            lock.lock()
            defer { lock.unlock() }
            guard let url = request.url else { return (400, "{}") }
            if url.host == "bkjx.wust.edu.cn" {
                if url.path.hasSuffix("blankPage.jsp") { return (200, "") }
                if url.path == "/jsxsd/grxx/xsxx" {
                    var rows = Array(repeating: Array(repeating: "synthetic", count: 5), count: 50)
                    rows[2] = ["院系：示例", "专业：示例", "", "班级：示例", "学号：202600000001"]
                    CompatibilitySamples.labelStudentCard(&rows)
                    return (200, "<table id='xjkpTable'><tbody>" + rows.map { "<tr>" + $0.map { "<td>" + $0 + "</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>")
                }
                return (404, "")
            }
            requested.append(url.lastPathComponent)
            if request.httpMethod == "GET", url.path.hasSuffix("/*default/index.do") {
                if remainsUnauthorized == false { return (200, "login-required") }
                if remainsUnauthorized != true { requiresSSO = false }
                return (200, "<html>application</html>")
            }
            guard request.httpMethod == "POST" else { return (400, "{}") }
            if requiresSSO { return (401, "{}") }
            switch url.path {
            case "/xsfw/sys/swpubapp/indexmenu/getAppConfig.do":
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard items.contains(URLQueryItem(name: "appId", value: "5446046383738452")),
                      items.contains(URLQueryItem(name: "appName", value: "dektapp")) else {
                    return (400, "{}")
                }
                initialized = true
                return (200, #"{"MODULES":[]}"#)
            case "/xsfw/sys/dektapp/modules/cjdcxManage/getCj.do":
                return initialized ? (200, #"{"code":"0","data":{"cj":[]}}"#) : (401, "{}")
            case "/xsfw/sys/dektapp/modules/cjdcxManage/getSzfzpj.do":
                return initialized ? (200, #"{"code":"0","data":{"ZXF":0,"PJ":"测试评价"}}"#) : (401, "{}")
            default:
                return (404, "{}")
            }
        }
    }
}
