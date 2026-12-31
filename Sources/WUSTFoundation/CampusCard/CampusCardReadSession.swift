import Foundation

/// Keep one instance per signed-in account. Close it before replacing the account.
/// The save closure must use an account-specific key. It runs synchronously on this actor
/// so a completed close is a barrier for outstanding saves.
public actor CampusCardReadSession {
    public typealias Save = @Sendable (CampusCardSessionSnapshot) throws -> Void
    private var client: CampusCardClient?
    private var generation = 0
    private var refresh: Task<Void, Error>?
    private let save: Save?
    private let warning: @Sendable (WUSTFailure) -> Void
    private let diagnostics: WUSTDiagnosticHandler?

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

    public var snapshot: CampusCardSessionSnapshot? { client?.snapshot }

    public func close() {
        client = nil
        refresh?.cancel()
        refresh = nil
        generation += 1
    }

    public func cardBalance() async throws -> Decimal {
        try await read(.balance) { try await $0.cardBalance() }
    }

    public func pickupRecords() async throws -> [CampusCardPickupRecord] {
        try await read(.pickupRecords) { try await $0.pickupRecords() }
    }

    public func transactionTypes() async throws -> [CampusCardTradeType] {
        try await read(.transactions) { try await $0.transactionTypes() }
    }

    public func balanceFilters() async throws -> CampusCardBalanceFilters {
        try await read(.transactions) { try await $0.balanceFilters() }
    }

    public func transactions(type: CampusCardTradeType, account: CampusCardBalanceAccount? = nil,
                             in range: ClosedRange<Date>? = nil, page: Int = 1, pageSize: Int = 10) async throws -> CampusCardTransactionPage {
        try await read(.transactions) { client in
            if let account {
                return try await client.balanceTransactions(account: account, type: type, in: range, page: page, pageSize: pageSize)
            }
            return try await client.transactions(type: type, in: range, page: page, pageSize: pageSize)
        }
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
