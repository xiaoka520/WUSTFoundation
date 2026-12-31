import Foundation

extension WUSTPage {
    /// 从当前页开始，顺序读取服务确认的后续页。仅适用于只读查询。
    ///
    /// - Parameters:
    ///   - operation: 原始查询所属的操作，用于归类分页异常。
    ///   - maximumPages: 包含当前页在内的读取上限。超过上限时抛出错误。
    ///   - fetch: 使用同一账号、相同筛选条件和页大小读取指定页码或链接。
    /// - Returns: 顺序拼接的完整结果，不去重业务记录。
    /// - Throws: 遇到未知游标、重复游标或读取失败时抛出错误，不返回部分列表。
    public func fetchAllItems(
        operation: WUSTOperation,
        maximumPages: Int,
        using fetch: @Sendable (WUSTPageContinuation) async throws -> Self
    ) async throws -> [Item] {
        do {
            guard maximumPages > 0 else { throw operation.issue(.business(.input), "maximumPages") }
            var page = self
            var numbers = Set<Int>()
            var urls = Set<URL>()
            if case .page(let first) = position { numbers.insert(first) }
            if case .url(let first) = position { urls.insert(first) }
            var values = [Item]()
            for index in 0..<maximumPages {
                try Task.checkCancellation()
                values.append(contentsOf: page.items)
                let cursor = page.next
                switch cursor {
                case .end: return values
                case .unknown: throw operation.issue(.business(.partial), "next")
                case .failed(let failure): throw failure
                case .page(let number):
                    guard number > 0, numbers.insert(number).inserted else {
                        throw operation.issue(.inconsistent, "next")
                    }
                case .url(let url):
                    guard urls.insert(url).inserted else { throw operation.issue(.inconsistent, "next") }
                }
                guard index < maximumPages - 1 else { throw operation.issue(.business(.partial), "maximumPages") }
                page = try await fetch(cursor)
                try Task.checkCancellation()
                if let actual = page.position, actual != cursor {
                    throw operation.issue(.inconsistent, "currentPage")
                }
            }
            throw operation.issue(.business(.partial), "maximumPages")
        } catch { throw operation.outward(error) }
    }
}

/// 一次一卡通查询的固定条件。翻页时仅改变页码。
/// 若查询跨月，请显式提供日期范围，避免默认月份发生变化。
public struct CampusCardTransactionQuery: Sendable {
    /// 从交易类别或余额筛选条件取得的服务端类型。
    public let type: CampusCardTradeType
    /// 非空时查询该账户的余额流水。
    public let account: CampusCardBalanceAccount?
    /// 按上海时区包含首尾两个自然日。省略时使用当前月。
    public let range: ClosedRange<Date>?
    /// 各页保持一致的请求条数。
    public let pageSize: Int

    /// 普通流水仅需类型。余额流水应使用同一份筛选结果中的账户与类型。
    public init(type: CampusCardTradeType, account: CampusCardBalanceAccount? = nil,
                in range: ClosedRange<Date>? = nil, pageSize: Int = 10) {
        self.type = type
        self.account = account
        self.range = range
        self.pageSize = pageSize
    }
}

extension CampusCardTransactionPage {
    /// 从第 1 页读取同一账号、同一筛选条件下的全部流水。页码从 1 开始。
    ///
    /// 总数、页大小或返回页码变化、同一流水号跨页重复、超过页数预算时抛出错误。
    /// 没有流水号时保留每笔交易，不以商户和金额猜测交易身份。
    public static func fetchAllTransactions(
        maximumPages: Int,
        isolation: isolated (any Actor)? = #isolation,
        using fetch: (Int) async throws -> CampusCardTransactionPage
    ) async throws -> [CampusCardTransaction] {
        let operation = WUSTOperation.transactions
        do {
            guard maximumPages > 0 else { throw operation.issue(.business(.input), "maximumPages") }
            var result = [CampusCardTransaction]()
            var identifiers = Set<WUSTIdentifier<CampusCardTransaction>>()
            var expectedTotal: Int?
            var expectedSize: Int?
            for number in 1...maximumPages {
                try Task.checkCancellation()
                let batch = try await fetch(number)
                try Task.checkCancellation()
                guard batch.page == number else { throw operation.issue(.inconsistent, "page") }
                if let expectedTotal, expectedTotal != batch.totalCount {
                    throw operation.issue(.inconsistent, "totalCount")
                }
                if let expectedSize, expectedSize != batch.pageSize {
                    throw operation.issue(.inconsistent, "pageSize")
                }
                expectedTotal = batch.totalCount
                expectedSize = batch.pageSize
                let bounds = try batch.validatedBounds()
                guard bounds.pages <= maximumPages else { throw operation.issue(.business(.partial), "maximumPages") }
                for record in batch.records {
                    if let id = record.identifier, !identifiers.insert(id).inserted {
                        throw operation.issue(.inconsistent, "list.journo")
                    }
                }
                result.append(contentsOf: batch.records)
                if bounds.next == nil { return result }
            }
            throw operation.issue(.business(.partial), "maximumPages")
        } catch { throw operation.outward(error) }
    }
}

extension WeLearnClient {
    /// 查询未完成的学习任务。沿用当前客户端的登录状态与续期策略。
    public func fetchCourseTasks() async throws -> [WeLearnPendingTask] {
        do { return try await pendingTasksCore() }
        catch { throw WUSTOperation.weLearnTasks.outward(error) }
    }
}

extension UtilityClient {
    /// 读取设备与可选支付方式。实际操作前应再次查询状态。
    public func fetchDeviceDetails(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        do { return try await detailsCore(device, credential: credential) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    /// 仅查询设备状态，不会启动设备。
    public func fetchDeviceStatus(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        do { return try await statusCore(device, credential: credential) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }
}

extension CampusCardClient {
    /// 读取当前凭证对应的一卡通余额。单位为人民币元。
    public func fetchCardBalance() async throws -> WUSTMoney {
        do {
            let amount = try await cardBalanceCore()
            guard let value = WUSTMoney(yuan: amount) else {
                throw WUSTOperation.balance.issue(.format, "balance")
            }
            return value
        } catch { throw WUSTOperation.balance.outward(error) }
    }
}

extension WUSTLoginClient {
    /// 读取超星课程任务。调用方可通过 missingLists 判断哪些列表不可用。
    public func fetchCourseTasks() async throws -> ChaoxingCourseTasks {
        do { return try await fetchChaoxingCourseTasksCore() }
        catch { throw WUSTOperation.inbox.outward(error) }
    }

    /// 查询书单元数据。与书目查询共用书单的类型化标识。
    public func fetchLibraryBooklistInfo(identifier: WUSTIdentifier<LibraryBooklist>) async throws -> LibraryBooklist {
        do { return try await fetchLibraryBooklistInfoCore(id: identifier.rawValue) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    /// 用当前账号书单的标识查询书目，保留原始书单号中的前导零。
    public func fetchLibraryBooklistBooks(
        identifier: WUSTIdentifier<LibraryBooklist>, page: Int = 1, pageSize: Int = 10
    ) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchLibraryBooklistBooksCore(id: identifier.rawValue, page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }
}

extension LaundryOrderService {
    /// 通过原订单或支付绑定中的订单标识查询结果。不会重新下单。
    public func fetchOrderDetail(
        identifier: WUSTIdentifier<LaundryOrder>, credential: LaundryCredential
    ) async throws -> LaundryOrderSnapshot {
        do { return try await fetchOrderDetailCore(orderID: identifier.rawValue, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }
}

extension SmartLaundryDiscovery {
    /// 通过原订单或账单中的订单标识查询结果。不会重新下单。
    public func fetchOrderDetail(
        identifier: WUSTIdentifier<SmartLaundryOrder>, credential: SmartLaundryCredential
    ) async throws -> SmartLaundryOrder {
        do { return try await fetchOrderDetailCore(orderID: identifier.rawValue, credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }
}
