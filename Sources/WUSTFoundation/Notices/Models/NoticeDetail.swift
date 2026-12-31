import Foundation

/// 通知正文中的链接标题与目标地址。
public struct NoticeLink: Codable, Hashable, Sendable {
    /// 条目的展示标题。
    public let title: String
    /// 当前记录对应的访问地址。
    public let url: URL
}

/// 通知正文中的图像地址和替代文字。
public struct NoticeImage: Codable, Hashable, Sendable {
    /// 当前记录对应的访问地址。
    public let url: URL
    /// 图片无法显示时使用的替代文字。
    public let alt: String?
}

/// 通知附件地址和来源页，下载时应保持会话一致。
public struct NoticeDocument: Codable, Hashable, Sendable {
    /// 当前记录对应的访问地址。
    public let url: URL
    /// 原始内容链接。
    public let sourceURL: URL
}

/// 通知正文、段落、图片和附件的集合。
public struct NoticeDetail: Codable, Hashable, Sendable {
    /// 记录的摘要说明。
    public let summary: NoticeSummary
    /// 提取后的纯文本。
    public let text: String
    /// 按原文顺序排列的段落。
    public let paragraphs: [String]
    /// 正文包含的图像。
    public let images: [NoticeImage]
    /// 正文关联的可下载附件。
    public let attachments: [NoticeLink]
    /// 正文关联链接。
    public let links: [NoticeLink]
    /// 查询到的文档。
    public let documents: [NoticeDocument]

    /// 是否含有可展示的正文。
    public var hasText: Bool { !text.isEmpty }
}
