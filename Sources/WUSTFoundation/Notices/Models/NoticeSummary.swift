import Foundation

/// 通知列表中的标题、来源、发布日期和详情地址。
public struct NoticeSummary: Codable, Hashable, Sendable {
    /// 该记录的数据来源。
    public let source: NoticeSource
    /// 条目的展示标题。
    public let title: String
    /// 当前记录对应的访问地址。
    public let url: URL
    /// 通知发布日期原文。
    public let publishedDate: String

    /// 将栏目、标题、详情地址和发布日期组合为通知摘要。
    public init(source: NoticeSource, title: String, url: URL, publishedDate: String) {
        self.source = source
        self.title = title
        self.url = url
        self.publishedDate = publishedDate
    }
}

/// 当前通知页、可见条目及前后页链接。
public struct NoticePage: Codable, Hashable, Sendable {
    /// 该记录的数据来源。
    public let source: NoticeSource
    /// 当前记录对应的访问地址。
    public let url: URL
    /// 当前页按服务顺序返回的记录。
    public let items: [NoticeSummary]
    /// 当前页面确认的上一页链接。
    public let previousPageURL: URL?
    /// 当前页面确认的下一页链接。
    public let nextPageURL: URL?
    /// 当前页码，首页为 1。
    public let currentPage: Int?
    /// 服务返回的总页数。
    public let totalPages: Int?
    /// 筛选后的条目数。
    public let filteredItemCount: Int
}
