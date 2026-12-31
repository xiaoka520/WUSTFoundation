import Foundation

/// 图书馆借阅、预约和费用统计，保留原始字段。
public struct LibraryStatistics: Codable, Hashable, Sendable {
    /// 保留原字段名的业务数据。
    public let fields: [String: LibraryJSONValue]

    /// 按原始字段名读取统计值，字段不存在时返回空值。
    public subscript(_ key: String) -> LibraryJSONValue? { fields[key] }

    /// 读取指定统计字段的整数值。字段缺失或无法精确表示为整数时返回 nil。
    public func integer(for key: String) -> Int? {
        fields[key]?.integerValue
    }

    /// 当前借阅总数。
    public var loanCount: Int? { integer(for: "loanCount") }
    /// 即将到期的借阅记录数。
    public var expireCount: Int? { integer(for: "expireCount") }
    /// 读者预约记录数。
    public var requestCount: Int? { integer(for: "requestCount") }
    /// 读者的书单总数。
    public var booklistCount: Int? { integer(for: "booklistCount") }

    /// 统计接口返回的欠费金额。未提供金额时为 nil，零表示明确无欠费。
    public var fineSum: Decimal? {
        switch fields["fineSum"] {
        case .integer(let value)?: return Decimal(value)
        case .number(let value)?: return JSONScalar.decimal(String(value))
        case .string(let value)?: return JSONScalar.decimal(value)
        default: return nil
        }
    }
}

/// 图书馆记录的字段名与原始 JSON 值。
public typealias LibraryRecord = [String: LibraryJSONValue]

/// 原始书单记录，带可选的书单标识。
public struct LibraryBooklist: Codable, Hashable, Sendable {
    /// 保留原字段名的业务数据。
    public let fields: LibraryRecord

    /// 当前资源在所属业务范围内的标识。
    public var id: String? {
        switch fields["_id"] {
        case .string(let value)?: return value
        case .integer(let value)?: return String(value)
        default: return nil
        }
    }

    /// 供界面展示的名称。
    public var name: String? { fields["booklistName"]?.stringValue }
    /// 书单封面链接。
    public var coverURL: String? { fields["coverUrl"]?.stringValue }
    /// 书单说明原文。
    public var description: String? { fields["description"]?.stringValue }
    /// 书单被访问的次数。
    public var clickCount: Int? { fields["_clickCount"]?.integerValue }
    /// 书单中的记录数。
    public var recordCount: Int? { fields["recordCount"]?.integerValue }
}

/// 图书馆分页结果，页码从一开始。
public struct LibraryPage<Item: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    /// 当前页码，首页为 1。
    public let currentPage: Int
    /// 单页请求的最大记录数。
    public let pageSize: Int
    /// 服务返回的总页数。
    public let totalPages: Int
    /// 所有页面的记录总数。
    public let totalItems: Int
    /// 当前页按服务顺序返回的记录。
    public let items: [Item]

    /// 使用服务端分页元数据和本页记录构造结果，页码从一开始。
    public init(currentPage: Int, pageSize: Int, totalPages: Int, totalItems: Int, items: [Item]) {
        self.currentPage = currentPage
        self.pageSize = pageSize
        self.totalPages = totalPages
        self.totalItems = totalItems
        self.items = items
    }

    func map<Other: Codable & Hashable & Sendable>(_ transform: (Item) throws -> Other) rethrows -> LibraryPage<Other> {
        LibraryPage<Other>(currentPage: currentPage, pageSize: pageSize, totalPages: totalPages,
                           totalItems: totalItems, items: try items.map(transform))
    }
}

/// One paging interpretation for every list endpoint. The library serves two shapes:
/// a full paging object, or a bare array that is already the complete result. Anything
/// else is refused rather than guessed at, so a page that claims to be another page, or
/// carries broken paging fields, surfaces as `payloadFailure` instead of wrong numbers.
struct LibraryPageParser: Sendable {
    func parse(_ payload: LibraryJSONValue, requestedPage: Int, requestedSize: Int) throws -> LibraryPage<LibraryJSONValue> {
        guard requestedPage >= 1, requestedSize >= 1 else { throw LibraryError.invalidPagination }
        switch payload {
        case .array(let items):
            // No paging envelope: the server returned everything there is.
            guard requestedPage == 1 else { throw LibraryError.payloadFailure(.pageMismatch) }
            return LibraryPage(currentPage: 1, pageSize: max(requestedSize, items.count),
                               totalPages: items.isEmpty ? 0 : 1, totalItems: items.count, items: items)
        case .object(let fields):
            guard case .array(let items)? = fields["items"] else { throw LibraryError.payloadFailure(.invalidList) }
            // An envelope with no paging fields is an unpaged object carrying its list: nothing to verify.
            let keys = ["currentPage", "pageSize", "totalPage", "total"]
            guard keys.contains(where: { fields[$0] != nil }) else {
                return try parse(.array(items), requestedPage: requestedPage, requestedSize: requestedSize)
            }
            // Any paging field present means all of them must be present and coherent.
            guard let currentPage = try field(fields, "currentPage", minimum: 1),
                  let pageSize = try field(fields, "pageSize", minimum: 1),
                  let totalPages = try field(fields, "totalPage", minimum: 0),
                  let total = try field(fields, "total", minimum: 0) else { throw LibraryError.payloadFailure(.invalidPageFields) }
            guard currentPage == requestedPage, pageSize == requestedSize else { throw LibraryError.payloadFailure(.pageMismatch) }
            guard let bounds = PageBounds(page: currentPage, size: pageSize, total: total),
                  totalPages == bounds.pages || (total == 0 && totalPages == 1) else {
                throw LibraryError.payloadFailure(.inconsistentPageCount)
            }
            guard items.count == bounds.expected else { throw LibraryError.payloadFailure(.inconsistentItemCount) }
            return LibraryPage(currentPage: currentPage, pageSize: pageSize,
                               totalPages: totalPages, totalItems: total, items: items)
        default:
            throw LibraryError.payloadFailure(.invalidList)
        }
    }

    /// A present-but-malformed field is a corrupted payload, not a missing one.
    private func field(_ fields: [String: LibraryJSONValue], _ key: String, minimum: Int) throws -> Int? {
        guard let value = fields[key] else { return nil }
        guard let number = value.integerValue, number >= minimum else { throw LibraryError.payloadFailure(.invalidPageFields) }
        return number
    }
}

/// 图书馆借阅统计及当前借阅、即将到期的首屏数据。
public struct LibraryDashboard: Sendable {
    /// 本次查询关联的统计信息。
    public let statistics: LibraryStatistics
    /// 当前借阅记录页。
    public let currentLoans: LibraryPage<LibraryLoan>
    /// 即将到期的借阅记录页。
    public let overdueSoon: LibraryPage<LibraryLoan>

    /// 将同一账号的统计数据、当前借阅及即将到期记录组成概览。
    public init(
        statistics: LibraryStatistics,
        currentLoans: LibraryPage<LibraryLoan>,
        overdueSoon: LibraryPage<LibraryLoan>
    ) {
        self.statistics = statistics
        self.currentLoans = currentLoans
        self.overdueSoon = overdueSoon
    }
}
