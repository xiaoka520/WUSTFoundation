import Foundation
import CoreFoundation

/// 按来源和日期策略读取通知列表、正文及附件。
public struct NoticeService: Sendable {
    /// Only transfer the campus site's own cookies from the in-flight school login.
    static func copyCampusCookies(from source: HTTPCookieStorage, to target: HTTPCookieStorage) {
        for cookie in source.cookies ?? [] where cookie.domain.lowercased() == "www.wust.edu.cn" {
            target.setCookie(cookie)
        }
    }

    private let datePolicy: NoticeDatePolicy
    private let maximumPDFBytes: Int

    /// 配置列表和正文共用的日期策略及 PDF 下载大小限制。
    public init(
        datePolicy: NoticeDatePolicy = NoticeDatePolicy(),
        maximumPDFBytes: Int = 20 * 1024 * 1024
    ) {
        self.datePolicy = datePolicy
        self.maximumPDFBytes = maximumPDFBytes
    }

    /// 读取通知列表。首次省略链接，后续使用同一栏目的下一页链接。
    public func fetchPage(
        source: NoticeSource,
        at pageURL: URL? = nil,
        using session: URLSession
    ) async throws -> NoticePage {
        do { return try await fetchPageCore(source: source, at: pageURL, using: session) }
        catch { throw WUSTOperation.notice.outward(error) }
    }

    func fetchPageCore(
        source: NoticeSource,
        at pageURL: URL? = nil,
        using session: URLSession
    ) async throws -> NoticePage {
        let url = pageURL ?? source.listURL
        guard NoticeURL.isList(url, source: source) else { throw NoticeError.unsupportedURL }
        _ = try datePolicy.resolve()
        let page = try await fetchHTML(url, using: session)
        guard page.url.path == url.path, NoticeURL.isList(page.url, source: source) else { throw NoticeError.unexpectedRedirect }
        return try NoticeListParser().parse(
            from: page.html, source: source, sourceURL: page.url,
            datePolicy: datePolicy
        )
    }

    /// 读取通知正文，保留附件信息。使用列表查询时的会话。
    public func fetchDetail(_ summary: NoticeSummary, using session: URLSession) async throws -> NoticeDetail {
        do { return try await fetchDetailCore(summary, using: session) }
        catch { throw WUSTOperation.notice.outward(error) }
    }

    func fetchDetailCore(_ summary: NoticeSummary, using session: URLSession) async throws -> NoticeDetail {
        guard NoticeURL.isUniversityURL(summary.url), NoticeURL.isArticle(summary.url) else {
            throw NoticeError.unsupportedURL
        }
        let range = try datePolicy.resolve()
        guard let date = NoticeDate.parseExact(summary.publishedDate) else { throw NoticeError.missingPublicationDate }
        guard range.allows(date) else { throw NoticeError.filteredPublicationDate }
        let page = try await fetchHTML(summary.url, using: session)
        guard NoticeURL.isArticle(page.url) else { throw NoticeError.unexpectedRedirect }
        return try NoticeDetailParser().parse(
            from: page.html, summary: summary, responseURL: page.url,
            datePolicy: datePolicy
        )
    }

    private func fetchHTML(_ url: URL, using session: URLSession) async throws -> (html: String, url: URL) {
        guard NoticeURL.isUniversityURL(url) else { throw NoticeError.unsupportedURL }
        let request = makeRequest(url)
        let result = try await fetchResponse(request, using: session)
        do { return (try result.businessHTMLText(), result.url) }
        catch HTTPError.invalidEncoding { throw NoticeError.invalidEncoding }
    }

    /// 下载通知附件。超过构造服务时指定的大小限制将中止读取。
    public func fetchPDF(_ document: NoticeDocument, using session: URLSession) async throws -> Data {
        do { return try await fetchPDFCore(document, using: session) }
        catch { throw WUSTOperation.notice.outward(error) }
    }

    func fetchPDFCore(_ document: NoticeDocument, using session: URLSession) async throws -> Data {
        guard maximumPDFBytes > 0 else { throw NoticeError.invalidConfiguration }
        guard NoticeURL.isUniversityURL(document.url), document.url.pathExtension.lowercased() == "pdf",
              NoticeURL.isUniversityURL(document.sourceURL), NoticeURL.isArticle(document.sourceURL) else {
            throw NoticeError.unsupportedURL
        }
        var request = makeRequest(document.url)
        request.setValue(document.sourceURL.absoluteString, forHTTPHeaderField: "Referer")
        let result = try await fetchResponse(request, using: session, maximumBytes: maximumPDFBytes)
        let data = result.data
        guard data.starts(with: Data("%PDF-".utf8)) else { throw NoticeError.invalidDocument }
        return data
    }

    private func fetchResponse(
        _ request: URLRequest, using session: URLSession, maximumBytes: Int = HTTPTransport.pageLimit
    ) async throws -> HTTPResponse {
        let result: HTTPResponse
        do {
            result = try await HTTPTransport().send(request, using: session, replay: .readOnly,
                                                    maximumResponseBytes: maximumBytes)
        } catch HTTPError.responseTooLarge {
            throw NoticeError.documentTooLarge
        } catch HTTPError.unexpectedRedirect {
            throw NoticeError.unexpectedRedirect
        } catch is HTTPError {
            throw WUSTOperation.notice.issue(.unexpectedContent, "http")
        }
        if try result.landedOnSchoolLogin() || result.http.statusCode == 401 {
            throw NoticeError.authenticationRequired
        }
        guard result.http.statusCode == 200 else { throw NoticeError.unexpectedStatusCode(result.http.statusCode) }
        guard NoticeURL.isUniversityURL(result.url) else { throw NoticeError.unexpectedRedirect }
        return result
    }

    private func makeRequest(_ url: URL) -> URLRequest {
        SiteConfiguration(timeout: 30).request(url: url)
    }
}
