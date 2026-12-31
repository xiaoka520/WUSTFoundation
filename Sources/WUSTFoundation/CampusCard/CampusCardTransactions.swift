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

/// 流水筛选条件中的交易代码和展示名称。
public struct CampusCardTradeType: Decodable, Sendable, Equatable {
    fileprivate let type: FilterCode
    /// 服务端筛选代码，传回时须保留前导零。
    public var code: String { type.text }
    /// 供界面展示的名称。
    public let name: String
}

/// 带有账户代码和可选余额的流水查询账户。
public struct CampusCardBalanceAccount: Decodable, Sendable, Equatable {
    fileprivate let typeCode: FilterCode
    /// 服务端筛选代码，传回时须保留前导零。
    public var code: String { typeCode.text }
    /// 供界面展示的名称。
    public let name: String
    /// 服务返回的人民币余额，缺失时不可视为零。
    public let balance: Decimal?

    private enum CodingKeys: CodingKey { case typeCode, typeName, balance }
    /// 解码账户代码、名称和可选余额，区分缺失余额和零余额。
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        typeCode = try fields.decode(FilterCode.self, forKey: .typeCode)
        name = try fields.decode(String.self, forKey: .typeName)
        let raw = try fields.decodeIfPresent(CampusCardScalar.self, forKey: .balance)
        balance = raw?.number
        if raw != nil, balance == nil { throw WUSTOperation.transactions.issue(.format, "balance") }
    }
}

/// 余额流水接口提供的账户和交易类型选项。
public struct CampusCardBalanceFilters: Decodable, Sendable, Equatable {
    /// 可供选择的流水账户。
    public let accounts: [CampusCardBalanceAccount]
    /// 可供选择的交易类型。
    public let tradeTypes: [CampusCardTradeType]
    private enum CodingKeys: String, CodingKey {
        case accounts = "accTypes"
        case tradeTypes
    }
}

/// 单笔流水的商户、日期、金额和交易后余额。
public struct CampusCardTransaction: Sendable, Equatable {
    /// 商户展示名称。
    public let merchantName: String
    /// 记录所对应的日期。
    public let date: String
    /// Yuan. Outgoing payments are negative, incoming payments positive.
    public let amount: Decimal
    /// Additional information from the balance ledger, when supplied.
    public let balance: Decimal?
    /// 记录的摘要说明。
    public let summary: String?
    /// 服务记录的创建时间。
    public let createdAt: String?
    /// 服务提供的流水号。
    public let transactionID: String?
    /// 交易是否标记为延迟入账。
    public let isDelayed: Bool?
}

/// 一页流水记录及其页码、每页条数和总数。
public struct CampusCardTransactionPage: Sendable, Equatable {
    /// 本页的业务记录。
    public let records: [CampusCardTransaction]
    /// 符合查询条件的总条数。
    public let totalCount: Int
    /// 当前查询的页码，首页为 1。
    public let page: Int
    /// 单页请求的最大记录数。
    public let pageSize: Int
    func validatedBounds() throws -> PageBounds {
        guard let bounds = PageBounds(page: page, size: pageSize, total: totalCount),
              records.count == bounds.expected else { throw WUSTOperation.transactions.issue(.inconsistent, "list") }
        return bounds
    }

    /// 当前页后是否还有记录。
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
        do {
            fromDate = try AcademicDate(date: dates.lowerBound).serviceDay
            toDate = try AcademicDate(date: dates.upperBound).serviceDay
        } catch {
            throw WUSTOperation.transactions.issue(.business(.input), "range")
        }
        tradeType = type.type
        accType = account?.typeCode
        pageNo = page - 1
        self.pageSize = pageSize
    }
}

private struct TradeResponse: Decodable {
    let list: [Row]
    let totalCount: CampusCardScalar

    struct Row: Decodable {
        let merchantName, date: String
        let amt: CampusCardScalar
        let balance, journo: CampusCardScalar?
        let summary, txDate: String?
        let `in`, delay: FlexibleFlag?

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
    /// 返回当前账号允许查询的普通流水类别。不要自行构造类别代码。
    public func fetchTransactionTypes() async throws -> [CampusCardTradeType] {
        do { return try await transactionTypesCore() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 兼容旧调用。新代码请使用 fetchTransactionTypes()。
    public func transactionTypes() async throws -> [CampusCardTradeType] {
        do { return try await fetchTransactionTypes() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    func transactionTypesCore() async throws -> [CampusCardTradeType] {
        try await post("user/tradeListType")
    }

    /// 返回余额流水的账户与交易类别。后续查询应沿用这里取得的筛选项。
    public func fetchBalanceFilters() async throws -> CampusCardBalanceFilters {
        do { return try await balanceFiltersCore() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 兼容旧调用。新代码请使用 fetchBalanceFilters()。
    public func balanceFilters() async throws -> CampusCardBalanceFilters {
        do { return try await fetchBalanceFilters() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    func balanceFiltersCore() async throws -> CampusCardBalanceFilters {
        try await post("user/tradeListConfig", payload: ["balance": true])
    }

    /// 单页普通流水。跨页复用查询条件时推荐使用 fetchTransactions(query:page:)。
    public func transactions(
        type: CampusCardTradeType, in range: ClosedRange<Date>? = nil,
        page: Int = 1, pageSize: Int = 10
    ) async throws -> CampusCardTransactionPage {
        do { return try await fetchTransactions(query: .init(type: type, in: range, pageSize: pageSize), page: page) }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 单页余额流水。账户和交易类型须来自同一组筛选条件。
    public func balanceTransactions(
        account: CampusCardBalanceAccount, type: CampusCardTradeType, in range: ClosedRange<Date>? = nil,
        page: Int = 1, pageSize: Int = 10
    ) async throws -> CampusCardTransactionPage {
        do {
            return try await fetchTransactions(query: .init(type: type, account: account, in: range, pageSize: pageSize), page: page)
        } catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 用同一组筛选条件查询普通或余额流水。页码从 1 开始。
    public func fetchTransactions(query: CampusCardTransactionQuery, page: Int = 1) async throws -> CampusCardTransactionPage {
        do { return try await tradePage(query, page: page) }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    private func tradePage(_ filter: CampusCardTransactionQuery, page: Int) async throws -> CampusCardTransactionPage {
        let account = filter.account
        let pageSize = filter.pageSize
        let query = try TradeQuery(range: filter.range, type: filter.type, account: account, page: page, pageSize: pageSize)
        let path = account == nil ? "user/tradeListByPage" : "user/balanceTradeList"
        let result: TradeResponse = try await post(path, payload: query)
        guard let count = result.totalCount.text.flatMap(Int.init), count >= 0 else {
            throw WUSTOperation.transactions.issue(.inconsistent, "totalCount")
        }
        let records = try result.list.map { try $0.transaction(ledger: account != nil) }
        let batch = CampusCardTransactionPage(records: records, totalCount: count, page: page, pageSize: pageSize)
        _ = try batch.validatedBounds()
        return batch
    }
}
