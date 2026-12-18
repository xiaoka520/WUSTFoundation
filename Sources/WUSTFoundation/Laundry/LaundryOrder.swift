import Foundation

public struct LaundryOrder: Decodable, Identifiable, Sendable {
    public let id: String
    public let orderType: Int
    public let orderStatus: Int
    /// Order payment amount in yuan, before any subsequent refunds.
    public let payPrice: Decimal?
    public let createdAt: Date?
    public let machineName: String?
    public let shopName: String?
    public let machineFunctionName: String?
    public let parentTypeId: String?

    private enum CodingKeys: String, CodingKey {
        case id, orderType, orderStatus, payPrice, createTime, machineName, shopName, machineFunctionName, parentTypeId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        orderType = try container.decode(Int.self, forKey: .orderType)
        orderStatus = try container.decode(Int.self, forKey: .orderStatus)
        if let text = try? container.decode(String.self, forKey: .payPrice) {
            payPrice = try? JSONDecoder().decode(Decimal.self, from: Data(text.utf8))
        } else {
            payPrice = try? container.decode(Decimal.self, forKey: .payPrice)
        }
        let createTime = try? container.decode(String.self, forKey: .createTime)
        createdAt = try? Self.parseTime(createTime)
        machineName = try container.decodeIfPresent(String.self, forKey: .machineName)
        shopName = try container.decodeIfPresent(String.self, forKey: .shopName)
        machineFunctionName = try container.decodeIfPresent(String.self, forKey: .machineFunctionName)
        if let numericType = try? container.decode(Int.self, forKey: .parentTypeId) {
            parentTypeId = String(numericType)
        } else {
            parentTypeId = try container.decodeIfPresent(String.self, forKey: .parentTypeId)
        }
    }

    static func parseTime(_ value: String?) throws -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.isLenient = false
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else {
            throw LaundryQueryError.responseFailure(.invalidTime)
        }
        return date
    }

    public var isRunningWasher: Bool {
        orderType == 1 && orderStatus == 2 && parentTypeId == "c9892cb4-bd78-40f6-83c2-ba73383b090a"
    }
}

public struct LaundryOrderPage: Sendable {
    public let total: Int
    public let items: [LaundryOrder]
    public let nextPage: Int?
}

public struct LaundryOrderSnapshot: Sendable {
    public let order: LaundryOrder
    public let estimatedCompletionTime: Date?
    public let observedAt: Date
    public let remainingSeconds: Int?

    public func remainingSeconds(at date: Date) -> Int? {
        guard let remainingSeconds else { return nil }
        let elapsed = max(0, date.timeIntervalSince(observedAt))
        return max(0, remainingSeconds - Int(min(elapsed.rounded(.down), Double(remainingSeconds))))
    }
}
