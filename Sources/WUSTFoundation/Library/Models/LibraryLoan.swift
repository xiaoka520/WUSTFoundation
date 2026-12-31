import Foundation

/// 单条借阅记录及其借阅、应还日期。
public struct LibraryLoan: Codable, Hashable, Sendable {
    /// 书目记录标识，同一书目可有多个馆藏副本。
    public let bibID: String?
    /// 条目的展示标题。
    public let title: String?
    /// 原记录署名。
    public let author: String?
    /// 图书借出日期原文。
    public let loanDate: String?
    /// 图书应还日期原文。
    public let dueDate: String?
    /// 记录所对应的地点。
    public let location: String?
    /// 馆藏副本的条形码。
    public let barcode: String?
    /// 图书的出版、分类和价格信息。
    public let attributes: LibraryBookAttributes?
    /// 馆藏流通状态原值。
    public let circulationStatus: LibraryJSONValue?
    /// 服务返回的状态原值。
    public let status: LibraryJSONValue?
    /// 图书临时馆藏位置。
    public let temporaryLocation: LibraryJSONValue?
    /// 图书在馆藏中的索书号。
    public let callNumber: LibraryJSONValue?

    enum CodingKeys: String, CodingKey {
        case bibID = "bibId"
        case title, author, loanDate, dueDate, location
        case barcode = "barCode"
        case attributes = "bibAttrs"
        case circulationStatus = "circStatus"
        case status
        case temporaryLocation = "tempLocation"
        case callNumber = "callNo"
    }
}

/// 馆藏图书的出版、价格和索书信息。
public struct LibraryBookAttributes: Codable, Hashable, Sendable {
    /// 图书的国际标准书号。
    public let isbn: String?
    /// 图书出版社。
    public let publisher: String?
    /// 图书出版年份原文。
    public let publishYear: String?
    /// 服务返回的标价。
    public let price: String?
    /// 图书在馆藏中的索书号。
    public let callNumber: String?
    /// 图书分类号。
    public let classNumber: String?

    enum CodingKeys: String, CodingKey {
        case isbn, publisher, price
        case publishYear = "pub_year"
        case callNumber = "callno"
        case classNumber = "classno"
    }
}
