import Foundation

/// Keep one instance per signed-in account. Close it before replacing the account.
/// The save closure must use an account-specific key. It runs synchronously on this actor
/// so a completed close is a barrier for outstanding saves.
public actor CampusCardReadSession {
    /// 刷新凭证后由调用方提供的持久化操作。
    public typealias Save = @Sendable (CampusCardSessionSnapshot) throws -> Void
    private var client: CampusCardClient?
    private var generation = 0
    private var refresh: Task<Void, Error>?
    private let save: Save?
    private let warning: @Sendable (WUSTFailure) -> Void
    private let diagnostics: WUSTDiagnosticHandler?

    /// 绑定一卡通客户端和可选诊断、凭证保存及保存失败回调。
    public init(client: CampusCardClient, diagnostics: WUSTDiagnosticHandler? = nil,
                save: Save? = nil, onPersistenceFailure: @escaping @Sendable (WUSTFailure) -> Void) {
        self.client = client
        self.diagnostics = diagnostics
        self.save = save
        self.warning = onPersistenceFailure
    }

    /// The current token pair may rotate while another read is in flight.
    public var currentClient: CampusCardClient? { client }

    /// Reuse the same refresh task for other operations. Never repeats the rejected request.
    public func replacement(for rejected: CampusCardClient) async throws -> CampusCardClient {
        try Task.checkCancellation()
        guard let active = client, active.belongsToSameSession(as: rejected) else { throw CancellationError() }
        if active.revision == rejected.revision { try await renew(active, id: UUID()) }
        try Task.checkCancellation()
        guard let client else { throw CancellationError() }
        return client
    }

    /// 当前会话或业务状态快照。
    public var snapshot: CampusCardSessionSnapshot? { client?.snapshot }

    /// 取消未完成的刷新并清除客户端。切换账号前应等待关闭完成。
    public func close() {
        client = nil
        refresh?.cancel()
        refresh = nil
        generation += 1
    }

    /// 查询可用余额，单位为元。凭证失效时复用同账号的刷新任务。
    public func cardBalance() async throws -> Decimal {
        do { return try await fetchCardBalance().yuan }
        catch { throw WUSTOperation.balance.outward(error) }
    }

    /// 查询当前账号的人民币余额，凭证过期时共享刷新任务。
    public func fetchCardBalance() async throws -> WUSTMoney {
        try await read(.balance) { try await $0.fetchCardBalance() }
    }

    /// 读取当前账号的领取记录。不会自动执行领取操作。
    public func fetchPickupRecords() async throws -> [CampusCardPickupRecord] {
        try await read(.pickupRecords) { try await $0.fetchPickupRecords() }
    }

    /// 兼容旧调用。新代码请使用 fetchPickupRecords()。
    public func pickupRecords() async throws -> [CampusCardPickupRecord] {
        do { return try await fetchPickupRecords() }
        catch { throw WUSTOperation.pickupRecords.outward(error) }
    }

    /// 取得普通流水查询的可用交易类别，保留服务端原始编码。
    public func fetchTransactionTypes() async throws -> [CampusCardTradeType] {
        try await read(.transactions) { try await $0.fetchTransactionTypes() }
    }

    /// 兼容旧调用。新代码请使用 fetchTransactionTypes()。
    public func transactionTypes() async throws -> [CampusCardTradeType] {
        do { return try await fetchTransactionTypes() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 取得余额流水的账户与交易类别。查询时使用同一份结果中的筛选项。
    public func fetchBalanceFilters() async throws -> CampusCardBalanceFilters {
        try await read(.transactions) { try await $0.fetchBalanceFilters() }
    }

    /// 兼容旧调用。新代码请使用 fetchBalanceFilters()。
    public func balanceFilters() async throws -> CampusCardBalanceFilters {
        do { return try await fetchBalanceFilters() }
        catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 查询指定页的普通流水或余额流水。指定账户时读取余额流水，页码从 1 开始。
    public func transactions(type: CampusCardTradeType, account: CampusCardBalanceAccount? = nil,
                             in range: ClosedRange<Date>? = nil, page: Int = 1, pageSize: Int = 10) async throws -> CampusCardTransactionPage {
        do {
            return try await fetchTransactions(query: .init(type: type, account: account, in: range, pageSize: pageSize), page: page)
        } catch { throw WUSTOperation.transactions.outward(error) }
    }

    /// 通过账号会话读取指定页，账户非空时读取余额流水。页码从 1 开始。
    public func fetchTransactions(query: CampusCardTransactionQuery, page: Int = 1) async throws -> CampusCardTransactionPage {
        try await read(.transactions) { try await $0.fetchTransactions(query: query, page: page) }
    }

    // Intentionally private: callers cannot register a payment or write for replay.
    private func read<T: Sendable>(_ operation: WUSTOperation,
                                   _ body: @escaping @Sendable (CampusCardClient) async throws -> T) async throws -> T {
        let id = UUID()
        for attempt in 0...1 {
            try Task.checkCancellation()
            if let refresh { try await refresh.value }
            guard let current = client else { throw CancellationError() }
            let version = generation
            let trace = ParsingDiagnostics.Trace(operation: operation, id: id, retry: attempt, handler: diagnostics)
            do {
                let value = try await trace.run { try await body(current) }
                try Task.checkCancellation()
                guard client != nil else { throw CancellationError() }
                return value
            } catch {
                try Task.checkCancellation()
                guard client != nil else { throw CancellationError() }
                guard attempt == 0, (error as? WUSTFailure)?.code == .accessExpired else { throw error }
                if generation == version { try await renew(current, id: id) }
            }
        }
        throw CancellationError()
    }

    private func renew(_ current: CampusCardClient, id: UUID) async throws {
        if let refresh { return try await refresh.value }
        let trace = ParsingDiagnostics.Trace(operation: .refresh, id: id, retry: 0, handler: diagnostics)
        // Keep transport and host diagnostics off the session actor. close() must be able
        // to cancel the exchange even while the network response is being processed.
        let task = Task.detached(priority: Task.currentPriority) {
            do {
                let next = try await trace.run { try await current.renewed() }
                try await self.install(next, id: id)
            } catch {
                await self.endRefresh()
                throw error
            }
        }
        refresh = task
        try await task.value
    }

    private func endRefresh() { refresh = nil }

    private func install(_ next: CampusCardClient, id: UUID) throws {
        try Task.checkCancellation()
        guard client != nil else { throw CancellationError() }
        client = next
        generation += 1
        refresh = nil
        do { try save?(next.snapshot) }
        catch {
            warning(.init(operation: .saveSnapshot, reason: .saveFailed, diagnosticID: id, fieldPath: []))
        }
    }
}
