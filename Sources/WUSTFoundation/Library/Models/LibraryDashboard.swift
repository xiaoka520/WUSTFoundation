import Foundation

public struct LibraryStatistics: Codable, Hashable, Sendable {
    public let fields: [String: LibraryJSONValue]

    public subscript(_ key: String) -> LibraryJSONValue? { fields[key] }

    public func integer(for key: String) -> Int? {
        fields[key]?.integerValue
    }

    public var loanCount: Int? { integer(for: "loanCount") }
    public var expireCount: Int? { integer(for: "expireCount") }
    public var requestCount: Int? { integer(for: "requestCount") }
    public var booklistCount: Int? { integer(for: "booklistCount") }

    public var fineSum: Decimal? {
        switch fields["fineSum"] {
        case .integer(let value)?: return Decimal(value)
        case .number(let value)?: return Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX"))
        case .string(let value)?: return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
        default: return nil
        }
    }
}

public typealias LibraryRecord = [String: LibraryJSONValue]

public struct LibraryBooklist: Codable, Hashable, Sendable {
    public let fields: LibraryRecord

    public var id: String? {
        switch fields["_id"] {
        case .string(let value)?: return value
        case .integer(let value)?: return String(value)
        default: return nil
        }
    }

    public var name: String? { fields["booklistName"]?.stringValue }
    public var coverURL: String? { fields["coverUrl"]?.stringValue }
    public var description: String? { fields["description"]?.stringValue }
    public var clickCount: Int? { fields["_clickCount"]?.integerValue }
    public var recordCount: Int? { fields["recordCount"]?.integerValue }
}

public struct LibraryPage<Item: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public let currentPage: Int
    public let pageSize: Int
    public let totalPages: Int
    public let totalItems: Int
    public let items: [Item]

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
            let fullPages = total / pageSize
            let remainder = total % pageSize
            let pageCount = fullPages + (remainder == 0 ? 0 : 1)
            guard totalPages == pageCount || (total == 0 && totalPages == 1) else {
                throw LibraryError.payloadFailure(.inconsistentPageCount)
            }
            let expectedCount = currentPage <= fullPages ? pageSize : (currentPage == pageCount ? remainder : 0)
            guard items.count == expectedCount else { throw LibraryError.payloadFailure(.inconsistentItemCount) }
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

public struct LibraryDashboard: Sendable {
    public let statistics: LibraryStatistics
    public let currentLoans: LibraryPage<LibraryLoan>
    public let overdueSoon: LibraryPage<LibraryLoan>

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
