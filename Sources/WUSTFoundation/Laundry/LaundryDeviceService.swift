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
        case .invalidRequest: "无法构造设备平台请求。"
        case .nonHTTPResponse: "设备平台服务未返回 HTTP 响应。"
        case .unexpectedRedirect: "设备平台请求返回了非预期地址。"
        case .invalidJSON: "无法解析设备平台返回的 JSON。"
        case .invalidFields: "设备平台响应字段缺失或类型不正确。"
        case .missingData: "设备平台响应缺少业务数据。"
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
    case responseFailure(LaundryResponseFailure)
    case unexpectedStatusCode(Int)
    case rejected(Int)
    public var errorDescription: String? {
        switch self {
        case .invalidQuery: "洗衣机查询参数无效。"
        case .responseFailure(let reason): reason.localizedDescription
        case .unexpectedStatusCode(let status): "洗衣机查询失败（HTTP \(status)）。"
        case .rejected(let code): "设备平台拒绝了设备查询（业务码 \(code)）。"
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
    public fileprivate(set) var currentPage: Int?
    private enum CodingKeys: CodingKey { case total, items }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        total = try fields.laundryInteger(forKey: .total)
        items = try fields.decode([LaundryShop].self, forKey: .items)
        guard total >= items.count else { throw WUSTOperation.deviceRead.issue(.inconsistent, "total") }
    }
}
public struct LaundryWasher: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let workStatus: Int?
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
        do { return try await fetchNearbyShopsCore(page: page) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchNearbyShopsCore(page: Int = 1) async throws -> LaundryShopPage {
        try await fetchNearbyShops(latitude: 30.439405, longitude: 114.268024, page: page)
    }
    public func fetchNearbyShops(latitude: Double, longitude: Double, page: Int = 1) async throws -> LaundryShopPage {
        do { return try await fetchNearbyShopsCore(latitude: latitude, longitude: longitude, page: page) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchNearbyShopsCore(latitude: Double, longitude: Double, page: Int = 1) async throws -> LaundryShopPage {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude), page > 0 else {
            throw LaundryQueryError.invalidQuery
        }
        let result: LaundryShopPage? = try await api.post("shop/nearby/list", fields: [
            "latitude": String(latitude), "longitude": String(longitude),
            "type": "7", "page": String(page), "pageSize": "10",
        ])
        guard var result else { throw LaundryQueryError.responseFailure(.missingData) }
        guard let bounds = PageBounds(page: page, size: 10, total: result.total),
              result.items.count == bounds.expected else { throw WUSTOperation.deviceRead.issue(.inconsistent, "items") }
        result.currentPage = page
        return result
    }
    public func fetchAvailableWashers(shopID: String, page: Int = 1) async throws -> LaundryWasherPage {
        do { return try await fetchAvailableWashersCore(shopID: shopID, page: page) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchAvailableWashersCore(shopID: String, page: Int = 1) async throws -> LaundryWasherPage {
        guard !shopID.isEmpty, page > 0 else { throw LaundryQueryError.invalidQuery }
        let result: WasherPayload<LaundryWasher>? = try await api.post("machineModel/near/machines", fields: [
            "shopId": shopID, "machineTypeId": "c9892cb4-bd78-40f6-83c2-ba73383b090a",
            "goodsPage": String(page), "pageSize": "100",
        ])
        guard let result else { throw LaundryQueryError.responseFailure(.missingData) }
        let nextPage = !result.items.isEmpty && result.goodsPage > page ? result.goodsPage : nil
        return LaundryWasherPage(items: result.items, nextPage: nextPage)
    }
    public func fetchInventory(shopID: String, shopName: String = "") async throws -> LaundryShopInventory {
        do { return try await fetchInventoryCore(shopID: shopID, shopName: shopName) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchInventoryCore(shopID: String, shopName: String = "") async throws -> LaundryShopInventory {
        let id = shopID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw LaundryQueryError.invalidQuery }
        let shop = LaundryShop(id: id, name: shopName, distance: nil, machineCount: nil, freeMachine: nil)
        return try await fetchInventory(for: shop)
    }
    public func fetchInventory(for shop: LaundryShop) async throws -> LaundryShopInventory {
        do { return try await fetchInventoryCore(for: shop) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchInventoryCore(for shop: LaundryShop) async throws -> LaundryShopInventory {
        let sorted = try await collectWashers { page in
            try await fetchAvailableWashers(shopID: shop.id, page: page)
        }
        let allDevices = shop.machineCount == sorted.count ? sorted : nil
        return LaundryShopInventory(shop: shop, allDevices: allDevices, availableDevices: sorted)
    }
    public func fetchWasherStatus(shopID: String, shopName: String = "") async throws -> LaundryShopInventory {
        do { return try await fetchWasherStatusCore(shopID: shopID, shopName: shopName) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchWasherStatusCore(shopID: String, shopName: String = "") async throws -> LaundryShopInventory {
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
            guard let next = result.nextPage, next > pageNumber else { break }
            guard !newDevices.isEmpty else { throw WUSTOperation.deviceRead.issue(.inconsistent, "goodsPage") }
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
        let goodsId: String
        let goodsName: String
        let deviceWorkStatus: Int?
        let expectEndTime: String?
        let endUseTimeValue: String?
        enum CodingKeys: String, CodingKey { case goodsId, goodsName, deviceWorkStatus, expectEndTime, endUseTimeValue }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            goodsId = try fields.laundryID(forKey: .goodsId)
            guard !goodsId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .goodsId, in: fields, debugDescription: "Empty device ID")
            }
            goodsName = try fields.decode(String.self, forKey: .goodsName)
            if fields.contains(.deviceWorkStatus), try !fields.decodeNil(forKey: .deviceWorkStatus) {
                deviceWorkStatus = try fields.laundryInteger(forKey: .deviceWorkStatus)
            } else { deviceWorkStatus = nil }
            expectEndTime = try fields.decodeIfPresent(String.self, forKey: .expectEndTime)
            endUseTimeValue = try fields.decodeIfPresent(String.self, forKey: .endUseTimeValue)
        }
        var washer: LaundryWasher {
            let running = deviceWorkStatus == 20
            let clock = expectEndTime.flatMap { time in
                time.range(of: #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) == nil ? nil : time
            }
            return LaundryWasher(
                id: goodsId, name: goodsName, workStatus: deviceWorkStatus,
                expectedEndTime: running ? clock : nil,
                remainingTimeText: running && endUseTimeValue != "" ? endUseTimeValue : nil
            )
        }
    }
    private struct WasherPayload<Item: Decodable>: Decodable {
        let items: [Item]
        let goodsPage: Int
        private enum CodingKeys: CodingKey { case items, goodsPage }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            items = try fields.decode([Item].self, forKey: .items)
            goodsPage = try fields.laundryInteger(forKey: .goodsPage)
            guard goodsPage >= 0 else { throw WUSTOperation.deviceRead.issue(.inconsistent, "goodsPage") }
        }
    }
}

extension LaundryShop {
    private enum CodingKeys: CodingKey { case id, name, distance, machineCount, freeMachine }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.laundryID(forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        distance = try fields.optionalInteger(forKey: .distance)
        machineCount = try fields.optionalInteger(forKey: .machineCount)
        freeMachine = try fields.optionalInteger(forKey: .freeMachine)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [distance, machineCount, freeMachine].compactMap({ $0 }).allSatisfy({ $0 >= 0 }),
              (freeMachine ?? 0) <= (machineCount ?? Int.max) else {
            throw WUSTOperation.deviceRead.issue(.inconsistent, "shop")
        }
    }
}

extension LaundryWasher {
    private enum CodingKeys: CodingKey { case id, name, workStatus, expectedEndTime, remainingTimeText }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.laundryID(forKey: .id)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WUSTOperation.deviceRead.issue(.format, "id")
        }
        name = try fields.decode(String.self, forKey: .name)
        workStatus = try fields.optionalInteger(forKey: .workStatus)
        expectedEndTime = try fields.decodeIfPresent(String.self, forKey: .expectedEndTime)
        remainingTimeText = try fields.decodeIfPresent(String.self, forKey: .remainingTimeText)
    }

    /// 仅解释已确认的状态码。未知值可通过 workStatus 继续读取。
    public enum State: Sendable, Equatable { case idle, running, stopped, unknown(Int?) }

    public var state: State {
        switch workStatus {
        case 10: .idle
        case 20: .running
        case 40: .stopped
        default: .unknown(workStatus)
        }
    }
}
