import Foundation
/// 跟踪单个订单的状态并保存最近一次查询快照。
public actor LaundryOrderMonitor {
    private let fetch: @Sendable () async throws -> LaundryOrderSnapshot
    private let now: @Sendable () -> Date
    private var cached: LaundryOrderSnapshot?
    private var pending: (id: UUID, task: Task<LaundryOrderSnapshot, Error>)?
    /// 指定被跟踪的订单号、所属账号凭证和订单查询服务。
    public init(
        orderID: String, credential: LaundryCredential,
        service: LaundryOrderService = LaundryOrderService(),
        initialSnapshot: LaundryOrderSnapshot? = nil
    ) {
        fetch = { try await service.fetchOrderDetail(orderID: orderID, credential: credential) }
        now = { Date() }
        cached = initialSnapshot?.order.id == orderID ? initialSnapshot : nil
    }
    init(
        now: @escaping @Sendable () -> Date,
        fetch: @escaping @Sendable () async throws -> LaundryOrderSnapshot
    ) {
        self.now = now
        self.fetch = fetch
    }
    /// 复用仍有效的订单快照，缓存过期时查询原订单。
    public func currentSnapshot() async throws -> LaundryOrderSnapshot {
        do { return try await currentSnapshotCore() }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func currentSnapshotCore() async throws -> LaundryOrderSnapshot {
        try Task.checkCancellation()
        let date = now()
        if let cached, let remaining = cached.remainingSeconds(at: date) {
            let age = date.timeIntervalSince(cached.observedAt)
            if age >= 0, age < Self.cacheLifetime(remainingSeconds: remaining) { return cached }
        }
        let operation: (id: UUID, task: Task<LaundryOrderSnapshot, Error>)
        if let pending {
            operation = pending
        } else {
            let fetch = self.fetch
            operation = (UUID(), Task { try await fetch() })
            pending = operation
        }
        do {
            let snapshot = try await operation.task.value
            if pending?.id == operation.id {
                cached = snapshot
                pending = nil
            }
            try Task.checkCancellation()
            return snapshot
        } catch {
            if pending?.id == operation.id { pending = nil }
            throw error
        }
    }
    private static func cacheLifetime(remainingSeconds: Int) -> TimeInterval {
        if remainingSeconds > 600 { return 120 }
        if remainingSeconds > 300 { return 60 }
        if remainingSeconds > 120 { return 30 }
        return 0
    }
}
