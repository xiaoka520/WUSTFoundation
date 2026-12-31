import Foundation
import Testing
@testable import WUSTFoundation

struct CreditProgressTests {
    @Test(arguments: [false, true])
    func parserFiltersOnlyZeroZeroCategoriesUnlessAllAreRequested(_ includeAll: Bool) throws {
        let parser = CreditProgressParser()
        let progress = try includeAll
            ? parser.parse(from: Self.html, includeAllGeneralElectives: true, includeAllCourseCategories: true)
            : parser.parse(from: Self.html)
        check(progress, includeAll: includeAll)
    }

    @Test(arguments: [false, true])
    func serviceForwardsTheOptionAndDefaultsToFiltering(_ includeAll: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CreditProgressProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = CreditProgressService()
        let progress = try await includeAll
            ? service.fetchCreditProgress(cookie: "synthetic-cookie", using: session, includeAllGeneralElectives: true, includeAllCourseCategories: true)
            : service.fetchCreditProgress(cookie: "synthetic-cookie", using: session)
        check(progress, includeAll: includeAll)
    }

    private func check(_ progress: CreditProgress, includeAll: Bool) {
        let retained = ["待修类别", "已有学分类别", "缺少要求学分", "缺少已获学分"]
        #expect(progress.generalElectives.map(\.name) == (includeAll ? ["零学分类别", "小数零学分类别"] + retained : retained))
        #expect(progress.courseCategories.map(\.name) == (includeAll ? ["零学分课程性质", "专业必修"] : ["专业必修"]))
    }

    @Test func mergedCreditsAndPartialPages() throws {
        let html = Self.html.replacingOccurrences(of: "<th>类别</th><th>要求学分</th><th>已获得学分</th>",
            with: #"<th rowspan="2">类　别</th><th colspan="2">学分</th></tr><tr><th>要求学分</th><th>已获得学分</th>"#)
            .replacingOccurrences(of: "<td>待修类别</td>", with: #"<td rowspan="2">待修类别</td>"#)
            .replacingOccurrences(of: "<td>已有学分类别</td>", with: "")
        let parser = CreditProgressParser()
        let items = try parser.parse(from: html).generalElectives
        #expect(items.prefix(2).map(\.name) == ["待修类别", "待修类别"])
        #expect(items[1].earnedCredits == 2)
        for bad in [html + "<div>共 2 页</div>", html.replacingOccurrences(of: "<td>2</td><td>0</td>", with: #"<td colspan="2">2</td>"#)] {
            #expect(throws: WUSTFailure.self) { try parser.parse(from: bad) }
        }
    }

    @Test func campusHTMLRequiresDeclaredFallbackEncoding() throws {
        let url = try #require(URL(string: "https://example.org"))
        for name in ["GB2312", "gb18030", "GBK", "utf-8"] {
            let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=\(name)"]))
            let page = HTTPResponse(data: Data([0xd6, 0xd0]), http: http, url: url)
            if name == "utf-8" { #expect(throws: HTTPError.self) { try page.htmlText() } }
            else { #expect(try page.htmlText() == "中") }
        }
    }

    fileprivate static let html = """
    <table id="byxf1">
      <tr><th>课程性质</th><th>课程属性</th><th>要求学分</th><th>已获得学分</th></tr>
      <tr><td>零学分课程性质</td><td>必修</td><td>0</td><td>0</td></tr>
      <tr><td>专业必修</td><td>必修</td><td>42</td><td>0</td></tr>
    </table>
    <table id="byxf2">
      <tr><th>类别</th><th>要求学分</th><th>已获得学分</th></tr>
      <tr><td>零学分类别</td><td>0</td><td>0</td></tr>
      <tr><td>小数零学分类别</td><td>0.00</td><td>0.0</td></tr>
      <tr><td>待修类别</td><td>2</td><td>0</td></tr>
      <tr><td>已有学分类别</td><td>0</td><td>2</td></tr>
      <tr><td>缺少要求学分</td><td></td><td>0</td></tr>
      <tr><td>缺少已获学分</td><td>0</td><td></td></tr>
    </table>
    <table id="byxf3">
      <tr><th>学期数</th><th>已修门数</th><th>已修学分</th><th>学期平均学分</th><th>不及格门数</th><th>不及格学分</th>
      <th>未选门数</th><th>未选学分</th><th>必修未获学分门数</th><th>必修未获学分</th></tr>
    </table>
    <table id="pyfakcxdmx">
      <tr><th>学期</th><th>课程编码</th><th>课程名称</th><th>课程学分</th><th>课程性质</th><th>课程属性</th><th>状态</th></tr>
    </table>
    """
}

private final class CreditProgressProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(CreditProgressTests.html.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
