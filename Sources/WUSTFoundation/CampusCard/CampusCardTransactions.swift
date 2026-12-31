import Foundation

// Preserve the server's JSON type and leading zeros when sending filter values back.
private enum FilterCode: Codable, Sendable, Equatable {
    case string(String), integer(Int)

    var text: String {
        switch self {
        case .string(let value): value
        case .integer(let value): String(value)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            self = .integer(try container.decode(Int.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        }
    }
}

public struct CampusCardTradeType: Decodable, Sendable, Equatable {
    fileprivate let type: FilterCode
    public var code: String { type.text }
    public let name: String
}

public struct CampusCardBalanceAccount: Decodable, Sendable, Equatable {
    fileprivate let typeCode: FilterCode
    public var code: String { typeCode.text }
    public let name: String
    public let balance: Decimal?

    private enum CodingKeys: CodingKey { case typeCode, typeName, balance }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        typeCode = try fields.decode(FilterCode.self, forKey: .typeCode)
        name = try fields.decode(String.self, forKey: .typeName)
        let raw = try fields.decodeIfPresent(CampusCardScalar.self, forKey: .balance)
        balance = raw?.number
        if raw != nil, balance == nil { throw WUSTOperation.transactions.issue(.format, "balance") }
    }
}

public struct CampusCardBalanceFilters: Decodable, Sendable, Equatable {
    public let accounts: [CampusCardBalanceAccount]
    public let tradeTypes: [CampusCardTradeType]
    private enum CodingKeys: String, CodingKey {
        case accounts = "accTypes"
        case tradeTypes
    }
}

public struct CampusCardTransaction: Sendable, Equatable {
    public let merchantName: String
    public let date: String
    /// Yuan. Outgoing payments are negative, incoming payments positive.
    public let amount: Decimal
    /// Additional information from the balance ledger, when supplied.
    public let balance: Decimal?
    public let summary: String?
    public let createdAt: String?
    public let transactionID: String?
    public let isDelayed: Bool?
}

public struct CampusCardTransactionPage: Sendable, Equatable {
    public let records: [CampusCardTransaction]
    public let totalCount: Int
    public let page: Int
    public let pageSize: Int
    public var hasMore: Bool {
        !records.isEmpty && PageBounds(page: page, size: pageSize, total: totalCount)?.next != nil
    }
}

private struct TradeQuery: Encodable {
    let fromDate, toDate: String
    let tradeType: FilterCode
    let accType: FilterCode?
    let pageNo, pageSize: Int

    init(range: ClosedRange<Date>?, type: CampusCardTradeType, account: CampusCardBalanceAccount?,
         page: Int, pageSize: Int) throws {
        guard page > 0, pageSize > 0 else { throw CampusCardError.invalidTransactionPage }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let dates: ClosedRange<Date>
        if let range {
            dates = range
        } else {
            guard let month = calendar.dateInterval(of: .month, for: Date()) else {
                throw WUSTOperation.transactions.issue(.inconsistent, "month")
            }
            dates = month.start...month.end.addingTimeInterval(-1)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        fromDate = formatter.string(from: dates.lowerBound)
        toDate = formatter.string(from: dates.upperBound)
        tradeType = type.type
        accType = account?.typeCode
        pageNo = page - 1
        self.pageSize = pageSize
    }
}

private struct TradeResponse: Decodable {
    let list: [Row]
    let totalCount: CampusCardScalar

    struct Flag: Decodable {
        let value: Bool
        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let flag = try? field.decode(Bool.self) {
                value = flag
            } else {
                switch try CampusCardScalar(from: decoder).text?.lowercased() {
                case "0", "false": value = false
                case "1", "true": value = true
                default: throw WUSTOperation.transactions.issue(.format, "flag")
                }
            }
        }
    }

    struct Row: Decodable {
        let merchantName, date: String
        let amt: CampusCardScalar
        let balance, journo: CampusCardScalar?
        let summary, txDate: String?
        let `in`, delay: Flag?

        func transaction(ledger: Bool) throws -> CampusCardTransaction {
            guard var amount = amt.number else { throw WUSTOperation.transactions.issue(.format, "amt") }
            if let balance, balance.number == nil { throw WUSTOperation.transactions.issue(.format, "balance") }
            if ledger {
                guard let incoming = self.in?.value else { throw WUSTOperation.transactions.issue(.missing, "in") }
                amount = incoming ? abs(amount) : -abs(amount)
            }
            return CampusCardTransaction(
                merchantName: merchantName, date: date, amount: amount,
                balance: balance?.number, summary: summary, createdAt: txDate,
                transactionID: journo?.text, isDelayed: delay?.value
            )
        }
    }
}

extension CampusCardClient {
    public func transactionTypes() async throws -> [CampusCardTradeType] {
        do { return try await transactionTypesCore() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    func transactionTypesCore() async throws -> [CampusCardTradeType] {
        try await post("user/tradeListType")
    }

    public func balanceFilters() async throws -> CampusCardBalanceFilters {
        do { return try await balanceFiltersCore() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    func balanceFiltersCore() async throws -> CampusCardBalanceFilters {
        try await post("user/tradeListConfig", payload: ["balance": true])
    }

    /// The first page is 1. Dates are inclusive in China Standard Time, defaulting to this month.
    public func transactions(
        type: CampusCardTradeType, in range: ClosedRange<Date>? = nil,
        page: Int = 1, pageSize: Int = 10
    ) async throws -> CampusCardTransactionPage {
        do { return try await transactionsCore(type: type, in: range, page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    func transactionsCore(
        type: CampusCardTradeType, in range: ClosedRange<Date>? = nil,
        page: Int = 1, pageSize: Int = 10
    ) async throws -> CampusCardTransactionPage {
        try await tradePage(type: type, account: nil, range: range, page: page, pageSize: pageSize)
    }

    /// Use the account and trade type returned together by balanceFilters().
    public func balanceTransactions(
        account: CampusCardBalanceAccount, type: CampusCardTradeType, in range: ClosedRange<Date>? = nil,
        page: Int = 1, pageSize: Int = 10
    ) async throws -> CampusCardTransactionPage {
        do { return try await balanceTransactionsCore(account: account, type: type, in: range, page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    func balanceTransactionsCore(
        account: CampusCardBalanceAccount, type: CampusCardTradeType, in range: ClosedRange<Date>? = nil,
        page: Int = 1, pageSize: Int = 10
    ) async throws -> CampusCardTransactionPage {
        try await tradePage(type: type, account: account, range: range, page: page, pageSize: pageSize)
    }

    private func tradePage(
        type: CampusCardTradeType, account: CampusCardBalanceAccount?, range: ClosedRange<Date>?,
        page: Int, pageSize: Int
    ) async throws -> CampusCardTransactionPage {
        let query = try TradeQuery(range: range, type: type, account: account, page: page, pageSize: pageSize)
        let path = account == nil ? "user/tradeListByPage" : "user/balanceTradeList"
        let result: TradeResponse = try await post(path, payload: query)
        guard let count = result.totalCount.text.flatMap(Int.init), count >= 0 else {
            throw WUSTOperation.transactions.issue(.inconsistent, "totalCount")
        }
        let records = try result.list.map { try $0.transaction(ledger: account != nil) }
        guard let bounds = PageBounds(page: page, size: pageSize, total: count),
              result.list.count == bounds.expected else {
            throw WUSTOperation.transactions.issue(.inconsistent, "list")
        }
        return CampusCardTransactionPage(
            records: records,
            totalCount: count, page: page, pageSize: pageSize
        )
    }
}
