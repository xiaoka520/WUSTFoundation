import Foundation

public enum LaundryResponseFailure: Error, Equatable, Sendable, LocalizedError {
    case invalidRequest
    case nonHTTPResponse
    case unexpectedRedirect
    case invalidJSON
    case invalidFields
    case missingData
    case invalidDeviceID
    case invalidDevice
    case invalidModes
    case invalidTrade
    case invalidOrders
    case orderMismatch
    case invalidTime
    case missingMessageID

    public var errorDescription: String? {
        switch self {
        case .invalidRequest: "无法构造胖乖请求。"
        case .nonHTTPResponse: "胖乖服务未返回 HTTP 响应。"
        case .unexpectedRedirect: "胖乖请求返回了非预期地址。"
        case .invalidJSON: "无法解析胖乖返回的 JSON。"
        case .invalidFields: "胖乖响应字段缺失或类型不正确。"
        case .missingData: "胖乖响应缺少业务数据。"
        case .invalidDeviceID: "扫码结果缺少有效的设备编号。"
        case .invalidDevice: "设备信息不完整或与请求的设备不符。"
        case .invalidModes: "设备模式重复或缺少编号、名称或价格。"
        case .invalidTrade: "创建订单后未收到有效的订单号或交易号，请先检查订单状态。"
        case .invalidOrders: "订单列表缺失或订单总数无效。"
        case .orderMismatch: "订单详情缺失或订单号与请求不一致。"
        case .invalidTime: "订单时间格式无效或超出范围。"
        case .missingMessageID: "淋浴解锁响应缺少消息编号。"
        }
    }
}

public enum LaundryQueryError: Error, Equatable, LocalizedError {
    case invalidQuery
    case invalidResponse
    case responseFailure(LaundryResponseFailure)
    case unexpectedStatusCode(Int)
    case rejected(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidQuery: "洗衣机查询参数无效。"
        case .responseFailure(let reason): reason.localizedDescription
        case .invalidResponse: "无法识别胖乖返回的设备数据。"
        case .unexpectedStatusCode(let status): "洗衣机查询失败（HTTP \(status)）。"
        case .rejected(let code): "胖乖拒绝了设备查询（业务码 \(code)）。"
        }
    }
}

public struct LaundryShop: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let distance: Int?
    public let machineCount: Int?
    public let freeMachine: Int?
}

public struct LaundryShopPage: Decodable, Sendable {
    public let total: Int
    public let items: [LaundryShop]
}

public struct LaundryWasher: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    /// Public status snapshot. The older availability endpoint omits this field.
    public let workStatus: Int?
    /// Local shop clock (HH:mm), only for a running washer.
    public let expectedEndTime: String?
    public let remainingTimeText: String?
}

public struct LaundryWasherPage: Sendable {
    public let items: [LaundryWasher]
    public let nextPage: Int?
}

public struct LaundryShopInventory: Sendable {
    public let shop: LaundryShop
    public let allDevices: [LaundryWasher]?
    public let availableDevices: [LaundryWasher]
}

public struct LaundryDeviceService: Sendable {
    private let api: LaundryAPI

    public init() {
        api = LaundryAPI(profile: .safari)
    }

    public init(session: URLSession) {
        api = LaundryAPI(profile: .safari, session: session)
    }

    public func fetchNearbyShops(page: Int = 1) async throws -> LaundryShopPage {
        try await fetchNearbyShops(latitude: 30.439405, longitude: 114.268024, page: page)
    }

    public func fetchNearbyShops(latitude: Double, longitude: Double, page: Int = 1) async throws -> LaundryShopPage {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude), page > 0 else {
            throw LaundryQueryError.invalidQuery
        }
        let result: LaundryShopPage? = try await api.post("shop/nearby/list", fields: [
            "latitude": String(latitude), "longitude": String(longitude),
            "type": "7", "page": String(page), "pageSize": "10",
        ])
        guard let result else { throw LaundryQueryError.responseFailure(.missingData) }
        return result
    }

    public func fetchAvailableWashers(shopID: String, page: Int = 1) async throws -> LaundryWasherPage {
        guard !shopID.isEmpty, page > 0 else { throw LaundryQueryError.invalidQuery }
        let result: WasherPayload<LaundryWasher>? = try await api.post("machineModel/near/machines", fields: [
            "shopId": shopID, "machineTypeId": "c9892cb4-bd78-40f6-83c2-ba73383b090a",
            "goodsPage": String(page), "pageSize": "100",
        ])
        guard let result else { throw LaundryQueryError.responseFailure(.missingData) }
        let nextPage = !result.items.isEmpty && result.goodsPage > page ? result.goodsPage : nil
        return LaundryWasherPage(items: result.items, nextPage: nextPage)
    }

    /// Fetch all pages of idle washers without looking up nearby shops.
    /// The optional name is for display only. The device endpoint does not report a total.
    public func fetchInventory(shopID: String, shopName: String = "") async throws -> LaundryShopInventory {
        let id = shopID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw LaundryQueryError.invalidQuery }
        let shop = LaundryShop(id: id, name: shopName, distance: nil, machineCount: nil, freeMachine: nil)
        return try await fetchInventory(for: shop)
    }

    public func fetchInventory(for shop: LaundryShop) async throws -> LaundryShopInventory {
        let sorted = try await collectWashers { page in
            try await fetchAvailableWashers(shopID: shop.id, page: page)
        }
        let allDevices = shop.machineCount == sorted.count ? sorted : nil
        return LaundryShopInventory(shop: shop, allDevices: allDevices, availableDevices: sorted)
    }

    /// Fetch a public snapshot of all washers, including occupied and unavailable machines.
    public func fetchWasherStatus(shopID: String, shopName: String = "") async throws -> LaundryShopInventory {
        let id = shopID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw LaundryQueryError.invalidQuery }
        let devices = try await collectWashers { page in
            let result: WasherPayload<WasherStatus>? = try await api.post("appointNew/near/newMachines", fields: [
                "shopId": id, "machineTypeId": "00", "orgId": "0",
                "goodsPage": String(page), "pageSize": "100",
            ])
            guard let result else { throw LaundryQueryError.responseFailure(.missingData) }
            return LaundryWasherPage(items: result.items.map(\.washer), nextPage: result.goodsPage)
        }
        let available = devices.filter { $0.workStatus == 10 }
        let shop = LaundryShop(id: id, name: shopName, distance: nil,
                               machineCount: devices.count, freeMachine: available.count)
        return LaundryShopInventory(shop: shop, allDevices: devices, availableDevices: available)
    }

    private func collectWashers(
        fetch: (Int) async throws -> LaundryWasherPage
    ) async throws -> [LaundryWasher] {
        var pageNumber = 1
        var seenIDs = Set<String>()
        var devices: [LaundryWasher] = []
        while true {
            let result = try await fetch(pageNumber)
            let newDevices = result.items.filter { seenIDs.insert($0.id).inserted }
            devices.append(contentsOf: newDevices)
            guard !newDevices.isEmpty, let next = result.nextPage, next > pageNumber else { break }
            pageNumber = next
        }
        return devices.sorted(by: Self.washerComesFirst)
    }

    private static func washerComesFirst(_ lhs: LaundryWasher, _ rhs: LaundryWasher) -> Bool {
        let left = washerSortKey(lhs.name)
        let right = washerSortKey(rhs.name)
        if left.area != right.area { return left.area < right.area }
        let comparison = left.name.localizedStandardCompare(right.name)
        if comparison == .orderedSame { return lhs.id < rhs.id }
        return comparison == .orderedAscending
    }

    private static func washerSortKey(_ name: String) -> (area: Int, name: String) {
        guard let direction = name.first, direction == "南" || direction == "北" else {
            return (2, name)
        }
        let suffix = name.dropFirst()
        let buildingAndMachine = suffix.hasPrefix("楼") ? suffix.dropFirst() : suffix
        guard buildingAndMachine.first?.isNumber == true else { return (2, name) }
        return (direction == "南" ? 0 : 1, String(buildingAndMachine))
    }

    private struct WasherStatus: Decodable {
        let goodsId: Int
        let goodsName: String
        let deviceWorkStatus: Int
        let expectEndTime: String?
        let endUseTimeValue: String?

        var washer: LaundryWasher {
            let running = deviceWorkStatus == 20
            let clock = expectEndTime.flatMap { time in
                time.range(of: #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) == nil ? nil : time
            }
            return LaundryWasher(
                id: String(goodsId), name: goodsName, workStatus: deviceWorkStatus,
                expectedEndTime: running ? clock : nil,
                remainingTimeText: running && endUseTimeValue != "" ? endUseTimeValue : nil
            )
        }
    }

    private struct WasherPayload<Item: Decodable>: Decodable {
        let items: [Item]
        let goodsPage: Int
    }
}
