import Foundation
/// 洗衣订单的原始状态、费用和时间信息。
public struct LaundryOrder: Decodable, Identifiable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 服务端原始订单类型码。
    public let orderType: Int
    /// 服务端原始订单状态码。
    public let orderStatus: Int
    /// 保留服务原单位的十进制支付金额。
    public let payPrice: Decimal?
    /// 服务记录的创建时间。
    public let createdAt: Date?
    /// 后端提供了非空的无效时间占位符时为 true，不会将其误作有效日期。
    public let hasInvalidCreationTime: Bool
    /// 设备展示名称。
    public let machineName: String?
    /// 门店展示名称。
    public let shopName: String?
    /// 订单对应的设备程序名称。
    public let machineFunctionName: String?
    /// 上级设备类型标识。
    public let parentTypeId: String?
    private enum CodingKeys: String, CodingKey {
        case id, orderType, orderStatus, payPrice, createTime, machineName, shopName, machineFunctionName, parentTypeId
    }
    /// 解码订单标识、状态、十进制金额和服务端时间。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.laundryID(forKey: .id)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Empty order ID")
        }
        orderType = try container.laundryInteger(forKey: .orderType)
        orderStatus = try container.laundryInteger(forKey: .orderStatus)
        payPrice = try container.optionalAmount(forKey: .payPrice)
        let rawTime = try container.optionalLaundryID(forKey: .createTime)
        do {
            createdAt = try Self.parseTime(rawTime)
            hasInvalidCreationTime = false
        } catch {
            // The provider also returns placeholder dates. Keep the order without inventing a date.
            ParsingDiagnostics.recordFallback(error)
            createdAt = nil
            hasInvalidCreationTime = true
        }
        machineName = try container.decodeIfPresent(String.self, forKey: .machineName)
        shopName = try container.decodeIfPresent(String.self, forKey: .shopName)
        machineFunctionName = try container.decodeIfPresent(String.self, forKey: .machineFunctionName)
        parentTypeId = try container.optionalLaundryID(forKey: .parentTypeId)
    }
    static func parseTime(_ value: String?) throws -> Date? {
        guard let value, !value.isEmpty else { return nil }
        guard let date = JSONScalar.campusDate(value) else {
            throw LaundryQueryError.responseFailure(.invalidTime)
        }
        return date
    }
    /// 订单是否对应正在运行的洗衣机。
    public var isRunningWasher: Bool {
        orderType == 1 && orderStatus == 2 && parentTypeId == "c9892cb4-bd78-40f6-83c2-ba73383b090a"
    }
}
/// 一页订单和后续页位置。
public struct LaundryOrderPage: Sendable {
    /// 本次查询请求的页码，从 1 开始。
    public let currentPage: Int
    /// 服务端原始计数。部分版本固定返回 1，请用 nextPage 判断能否继续。
    public let total: Int
    /// 当前页按服务顺序返回的记录。
    public let items: [LaundryOrder]
    /// 后续页码，判断是否完整应检查分页状态。
    public let nextPage: Int?
}
/// 在指定时刻观测到的订单与预计结束时间。
public struct LaundryOrderSnapshot: Sendable {
    /// 本次查询对应的订单。
    public let order: LaundryOrder
    /// 根据订单状态和剩余时间推算的完成时刻。
    public let estimatedCompletionTime: Date?
    /// 获取本次状态快照的时刻。
    public let observedAt: Date
    /// 观测时剩余的秒数，缺失时不能推断任务结束。
    public let remainingSeconds: Int?
    /// 按给定时刻与预计结束时间估算剩余秒数，不能据此确认设备空闲。
    public func remainingSeconds(at date: Date) -> Int? {
        guard let remainingSeconds else { return nil }
        let elapsed = max(0, date.timeIntervalSince(observedAt))
        return max(0, remainingSeconds - Int(min(elapsed.rounded(.down), Double(remainingSeconds))))
    }
}


extension KeyedDecodingContainer {
    func laundryInteger(forKey key: Key) throws -> Int {
        try decode(FlexibleInteger.self, forKey: key).value
    }

    func optionalAmount(forKey key: Key) throws -> Decimal? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let text = try? decode(String.self, forKey: key) {
            if let amount = JSONScalar.decimal(text) { return amount }
            else {
                throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid amount")
            }
        }
        return try decode(Decimal.self, forKey: key)
    }
}
