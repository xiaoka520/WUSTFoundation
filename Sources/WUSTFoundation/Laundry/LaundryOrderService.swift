import Foundation
/// 按账号凭证读取订单列表和详情。
public struct LaundryOrderService: Sendable {
    private let api: LaundryAPI
    /// 创建可按原单查询状态的服务。
    public init() { api = LaundryAPI(profile: .safari) }
    /// 使用调用方提供的网络会话，后续请求沿用该会话的配置。
    public init(session: URLSession) { api = LaundryAPI(profile: .safari, session: session) }
    /// 分页读取订单。首屏从第 1 页开始，使用结果的 next 决定后续查询。
    public func fetchOrders(credential: LaundryCredential, page: Int = 1) async throws -> LaundryOrderPage {
        do { return try await fetchOrdersCore(credential: credential, page: page) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchOrdersCore(credential: LaundryCredential, page: Int = 1, size: Int = 10) async throws -> LaundryOrderPage {
        guard size > 0, page > 0, page <= Int.max / size, page < Int.max else { throw LaundryQueryError.invalidQuery }
        let first = try await orderList(credential, page: 1, size: size)
        let paging = try OrderPaging(first: first, requestedSize: size)
        let payload: OrderPagePayload
        var next = try paging.next(after: 1, payload: first)
        if page == 1 {
            payload = first
        } else {
            payload = try await orderList(credential, page: page, size: paging.size)
            next = try paging.next(after: page, payload: payload)
            try first.rejectOverlap(with: payload)
        }
        if page == 1, next != nil, paging.size < size {
            // A short first page alone cannot distinguish a server cap from the last page.
            let probe = try await orderList(credential, page: 2, size: paging.size)
            _ = try paging.next(after: 2, payload: probe)
            try first.rejectOverlap(with: probe)
            if probe.items.isEmpty { next = nil }
        }
        return LaundryOrderPage(currentPage: page, total: payload.total, items: payload.items, nextPage: next)
    }

    private func orderList(_ credential: LaundryCredential, page: Int, size: Int) async throws -> OrderPagePayload {
        try Task.checkCancellation()
        let response: LaundryAPI.Response<OrderPagePayload> = try await authenticatedRequest(
            "order/list", method: "GET",
            fields: ["page": String(page), "pageSize": String(size)], credential: credential
        )
        let payload = try response.requiredData(for: .deviceRead)
        guard payload.items.count <= size else { throw WUSTOperation.deviceRead.issue(.inconsistent, "items") }
        guard Set(payload.items.map(\.id)).count == payload.items.count else {
            throw WUSTOperation.deviceRead.issue(.inconsistent, "items.id")
        }
        return payload
    }

    // One production variant returns total=1 on every page. Establish the effective
    // page size from page one, then keep it fixed so a short last page cannot shift offsets.
    private struct OrderPaging {
        let size: Int
        let total: Int

        init(first: OrderPagePayload, requestedSize: Int) throws {
            total = first.total
            if first.items.isEmpty {
                guard total == 0 || total == 1 else { throw WUSTOperation.deviceRead.issue(.inconsistent, "items") }
                size = requestedSize
            } else {
                size = first.items.count
            }
        }

        func next(after page: Int, payload: OrderPagePayload) throws -> Int? {
            guard payload.total == total else { throw WUSTOperation.deviceRead.issue(.inconsistent, "total") }
            if total == 1 { return payload.items.count == size ? page + 1 : nil }
            guard let bounds = PageBounds(page: page, size: size, total: total),
                  payload.items.count == bounds.expected else { throw WUSTOperation.deviceRead.issue(.inconsistent, "items") }
            return bounds.next
        }
    }
    /// 按原订单号查询当前状态，适用于写入结果未知时核对。
    public func fetchOrderDetail(
        orderID: String, credential: LaundryCredential
    ) async throws -> LaundryOrderSnapshot {
        do { return try await fetchOrderDetailCore(orderID: orderID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchOrderDetailCore(
        orderID: String, credential: LaundryCredential
    ) async throws -> LaundryOrderSnapshot {
        guard !orderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LaundryQueryError.invalidQuery
        }
        let response: LaundryAPI.Response<OrderDetailPayload> = try await authenticatedRequest(
            "order/detail", method: "POST", fields: ["orderId": orderID], credential: credential
        )
        let payload = try response.requiredData(for: .deviceRead)
        guard payload.order.id == orderID else {
            throw WUSTOperation.deviceRead.issue(.inconsistent, "data.id")
        }
        let completionTime = try LaundryOrder.parseTime(payload.completeTime)
        let seconds: Int?
        if payload.order.isRunningWasher, let completionTime {
            let duration = max(0, completionTime.timeIntervalSince(response.serverDate).rounded(.up))
            guard duration < Double(Int.max) else { throw LaundryQueryError.responseFailure(.invalidTime) }
            seconds = Int(duration)
        } else {
            seconds = nil
        }
        return LaundryOrderSnapshot(
            order: payload.order, estimatedCompletionTime: completionTime,
            observedAt: response.observedAt, remainingSeconds: seconds
        )
    }
    /// 遍历订单并查询运行中的设备。重复订单或页数矛盾时中止。
    public func fetchRunningWashers(credential: LaundryCredential) async throws -> [LaundryOrderSnapshot] {
        do { return try await fetchRunningWashersCore(credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchRunningWashersCore(credential: LaundryCredential) async throws -> [LaundryOrderSnapshot] {
        let first = try await orderList(credential, page: 1, size: 100)
        let paging = try OrderPaging(first: first, requestedSize: 100)
        var page = try paging.next(after: 1, payload: first)
        var seenIDs = Set(first.items.map(\.id))
        var orders = first.items.filter(\.isRunningWasher)
        while let current = page {
            guard current <= 100 else { throw WUSTOperation.deviceRead.issue(.business(.partial), "items") }
            let result = try await orderList(credential, page: current, size: paging.size)
            page = try paging.next(after: current, payload: result)
            for order in result.items {
                guard seenIDs.insert(order.id).inserted else { throw WUSTOperation.deviceRead.issue(.inconsistent, "items.id") }
                if order.isRunningWasher { orders.append(order) }
            }
        }
        if seenIDs.count > first.items.count {
            // A deletion at the head can skip an order without a duplicate or total change.
            let check = try await orderList(credential, page: 1, size: 100)
            guard check.total == first.total, check.items.elementsEqual(first.items, by: {
                $0.id == $1.id && $0.isRunningWasher == $1.isRunningWasher
            }) else { throw WUSTOperation.deviceRead.issue(.inconsistent, "items") }
        }
        var snapshots: [LaundryOrderSnapshot] = []
        for order in orders {
            let snapshot = try await fetchOrderDetailCore(orderID: order.id, credential: credential)
            if snapshot.order.isRunningWasher { snapshots.append(snapshot) }
        }
        return snapshots
    }
    private func authenticatedRequest<Payload: Decodable>(
        _ path: String, method: String, fields: [String: String], credential: LaundryCredential
    ) async throws -> LaundryAPI.Response<Payload> {
        guard !credential.token.isEmpty else { throw LaundryAuthError.loginRequired }
        var fields = fields
        fields["token"] = credential.token
        do {
            return try await api.request(path, method: method, fields: fields)
        } catch LaundryQueryError.rejected(2) {
            throw LaundryAuthError.loginRequired
        }
    }
    private struct OrderPagePayload: Decodable {
        let total: Int
        let items: [LaundryOrder]
        func rejectOverlap(with other: Self) throws {
            guard Set(items.map(\.id)).isDisjoint(with: other.items.map(\.id)) else {
                throw WUSTOperation.deviceRead.issue(.inconsistent, "items.id")
            }
        }

        private enum CodingKeys: CodingKey { case items, total }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            items = try fields.decode([LaundryOrder].self, forKey: .items)
            total = try fields.laundryInteger(forKey: .total)
        }
    }
    private struct OrderDetailPayload: Decodable {
        let order: LaundryOrder
        let completeTime: String?
        private enum CodingKeys: String, CodingKey { case completeTime }
        init(from decoder: Decoder) throws {
            order = try LaundryOrder(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            completeTime = try container.decodeIfPresent(String.self, forKey: .completeTime)
        }
    }
}
