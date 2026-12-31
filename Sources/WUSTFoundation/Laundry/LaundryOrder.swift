import Foundation
public struct LaundryOrder: Decodable, Identifiable, Sendable {
    public let id: String
    public let orderType: Int
    public let orderStatus: Int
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
        id = try container.laundryID(forKey: .id)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Empty order ID")
        }
        orderType = try container.laundryInteger(forKey: .orderType)
        orderStatus = try container.laundryInteger(forKey: .orderStatus)
        payPrice = try container.optionalAmount(forKey: .payPrice)
        do { createdAt = try Self.parseTime(container.optionalLaundryID(forKey: .createTime)) }
        catch {
            // The provider also returns placeholder dates. Keep the order without inventing a date.
            ParsingDiagnostics.recordFallback(error)
            createdAt = nil
        }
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
        if let date = OrderTimestamp.parse(value) { return date }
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


extension KeyedDecodingContainer {
    func laundryInteger(forKey key: Key) throws -> Int {
        if let text = try? decode(String.self, forKey: key) {
            guard let value = Int(text) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid integer")
            }
            return value
        }
        return try decode(Int.self, forKey: key)
    }

    func optionalAmount(forKey key: Key) throws -> Decimal? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let text = try? decode(String.self, forKey: key) {
            do { return try JSONDecoder().decode(Decimal.self, from: Data(text.utf8)) }
            catch {
                throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid amount")
            }
        }
        return try decode(Decimal.self, forKey: key)
    }
}


enum OrderTimestamp {
    static func parse(_ text: String) -> Date? {
        if [10, 13].contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
           let epoch = Int64(text) {
            return Date(timeIntervalSince1970: Double(epoch) / (text.utf8.count == 13 ? 1000 : 1))
        }
        guard text.contains("T") else { return nil }
        return (try? Date(text, strategy: .iso8601))
            ?? (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}
