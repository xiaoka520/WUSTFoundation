import Foundation
import SwiftSoup

/// 从栏目页解析通知摘要和可信分页链接。
public struct NoticeListParser: Sendable {
    /// 创建用于识别通知条目和栏目分页链接的解析器。
    public init() {}

    /// 在指定栏目中解析通知列表与翻页链接。无法确认翻页目标时不会猜测地址。
    public func parse(
        from html: String,
        source: NoticeSource,
        sourceURL: URL,
        datePolicy: NoticeDatePolicy = NoticeDatePolicy()
    ) throws -> NoticePage {
        do { return try parseCore(from: html, source: source, sourceURL: sourceURL, datePolicy: datePolicy) }
        catch { throw WUSTOperation.notice.outward(error) }
    }

    func parseCore(
        from html: String,
        source: NoticeSource,
        sourceURL: URL,
        datePolicy: NoticeDatePolicy = NoticeDatePolicy()
    ) throws -> NoticePage {
        guard NoticeURL.isList(sourceURL, source: source) else { throw NoticeError.unsupportedURL }
        let range = try datePolicy.resolve()
        let document = try SwiftSoup.parse(html)
        var rows = try document.select(".news_list_date li, .new_list .liebiao li").array()
        if rows.isEmpty {
            rows = try document.select("li").array()
        }
        var items: [NoticeSummary] = []
        var seen = Set<URL>()
        var recognizedRows = 0
        var filteredCount = 0
        for row in rows {
            var article: (element: Element, url: URL)?
            for link in try row.select("a[href]") {
                if let url = NoticeURL.resolve(try link.attr("href"), relativeTo: sourceURL), NoticeURL.isArticle(url) {
                    article = (link, url)
                    break
                }
            }
            guard let article else { continue }
            recognizedRows += 1
            guard let date = try publicationDate(in: row), range.allows(date) else {
                filteredCount += 1
                continue
            }
            guard seen.insert(article.url).inserted else { continue }
            let attributeTitle = try article.element.attr("title").trimmingCharacters(in: .whitespacesAndNewlines)
            let ownTitle = article.element.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
            let title: String
            if !attributeTitle.isEmpty {
                title = attributeTitle
            } else if !ownTitle.isEmpty {
                title = ownTitle
            } else if let nested = try article.element.select(".news_title, .title, h3").first() {
                title = try nested.text().trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                title = try article.element.text().trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !title.isEmpty else { throw NoticeError.titleNotFound }
            items.append(NoticeSummary(source: source, title: title, url: article.url, publishedDate: date.value))
        }
        guard recognizedRows > 0 else { throw NoticeError.listNotFound }

        var previous: URL?
        var next: URL?
        var pageNumbers: [Int] = []
        var currentPage: Int?
        let containers = try document.select(".p_pages, .pagination, nav[aria-label=分页]").array()
        for pagination in containers {
            for current in try pagination.select(".p_no_d, [aria-current=page]") {
                guard let number = Int(try current.text()), number > 0,
                      currentPage == nil || currentPage == number else {
                    throw WUSTOperation.notice.issue(.inconsistent, "currentPage")
                }
                currentPage = number
            }
            for node in try pagination.select(".p_no, .p_no_d, a[href], [aria-current=page]") {
                if let value = Int(try node.text()), value > 0 { pageNumbers.append(value) }
            }
        }
        let links = try document.select(".p_pages a[href], .pagination a[href], nav[aria-label=分页] a[href], a[rel=next], a[rel=prev]")
        for link in links {
            if link.hasAttr("disabled") || link.hasClass("disabled") { continue }
            if try link.attr("aria-disabled") == "true" { continue }
            let labels = try [link.text(), link.attr("aria-label")].map { $0.filter { !$0.isWhitespace } }
            let rel = try link.attr("rel").lowercased().split(separator: " ")
            let forward = rel.contains("next") || labels.contains { ["下页", "下一页"].contains($0) }
            let backward = rel.contains("prev") || labels.contains { ["上页", "上一页"].contains($0) }
            guard forward || backward else { continue }
            guard forward != backward,
                  let url = NoticeURL.resolve(try link.attr("href"), relativeTo: sourceURL),
                  NoticeURL.isList(url, source: source), url.fragment == nil, url.path != sourceURL.path,
                  (forward ? next : previous).map({ $0 == url }) ?? true else {
                throw WUSTOperation.notice.issue(.inconsistent, "pagination")
            }
            if forward { next = url } else { previous = url }
        }
        if sourceURL.path == source.listURL.path {
            guard currentPage == nil || currentPage == 1 else { throw WUSTOperation.notice.issue(.inconsistent, "currentPage") }
            currentPage = 1
        }
        if let next, previous == next { throw WUSTOperation.notice.issue(.inconsistent, "pagination") }
        return NoticePage(
            source: source, url: sourceURL, items: items,
            previousPageURL: previous, nextPageURL: next,
            currentPage: currentPage, totalPages: next == nil && currentPage == pageNumbers.max() ? currentPage : nil, filteredItemCount: filteredCount
        )
    }

    private func publicationDate(in row: Element) throws -> NoticeDate? {
        if let year = try row.select(".news_date_yy").first(),
           let monthDay = try row.select(".news_date_md").first() {
            return NoticeDate.extract(from: try year.text() + "-" + monthDay.text())
        }
        for element in try row.select("time, .time, .date") {
            let attribute = try element.attr("datetime")
            if !attribute.isEmpty { return NoticeDate.extract(from: attribute) }
            return NoticeDate.extract(from: try element.text())
        }
        for element in try row.select("span") {
            let value = try element.text().trimmingCharacters(in: .whitespacesAndNewlines)
            if value.range(of: #"\A[\[【(]?\s*[0-9]{4}\s*[-年/.]\s*[0-9]{1,2}\s*[-月/.]\s*[0-9]{1,2}日?\s*[\]】)]?\z"#, options: .regularExpression) != nil {
                return NoticeDate.extract(from: value)
            }
        }
        return NoticeDate.extract(from: row.ownText())
    }
}
