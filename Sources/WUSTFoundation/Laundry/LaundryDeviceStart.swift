import Foundation

public struct LaundryScannedDevice: Decodable, Identifiable, Sendable {
    public let id: String
    public let shopID: String?
    public let categoryCode: String?
    public let categoryName: String?
    public let type: String?
    public let jumpToAlipay: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, shopID = "shopId", categoryCode, categoryName, type, jumpToAlipay = "jumpToAlipayFlag"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.laundryID(forKey: .id)
        shopID = try c.optionalLaundryID(forKey: .shopID)
        categoryCode = try c.decodeIfPresent(String.self, forKey: .categoryCode)
        categoryName = try c.decodeIfPresent(String.self, forKey: .categoryName)
        type = try c.optionalLaundryID(forKey: .type)
        jumpToAlipay = try c.decodeIfPresent(Bool.self, forKey: .jumpToAlipay)
    }
}

public struct LaundryDeviceDetails: Decodable, Identifiable, Sendable {
    public var id: String { goodsID }
    public let goodsID: String
    public let name: String
    public let organizationID: String
    public let organizationName: String?
    public let categoryCode: String?
    public let deviceID: String?
    public let communication: String?
    public let brandName: String?
    public let soldState: Int?
    public let supportAppUserFinish: Bool?
    public let payTypes: [Int]

    private enum CodingKeys: String, CodingKey {
        case goodsID = "goodsId", name, organizationID = "orgId", organizationName = "orgName"
        case categoryCode, deviceID = "deviceId", communication, brandName, soldState, payTypes, supportAppUserFinish
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goodsID = try c.laundryID(forKey: .goodsID)
        name = try c.decode(String.self, forKey: .name)
        organizationID = try c.laundryID(forKey: .organizationID)
        organizationName = try c.decodeIfPresent(String.self, forKey: .organizationName)
        categoryCode = try c.decodeIfPresent(String.self, forKey: .categoryCode)
        deviceID = try c.optionalLaundryID(forKey: .deviceID)
        communication = try c.decodeIfPresent(String.self, forKey: .communication)
        brandName = try c.decodeIfPresent(String.self, forKey: .brandName)
        soldState = try c.decodeIfPresent(Int.self, forKey: .soldState)
        supportAppUserFinish = try c.decodeIfPresent(Bool.self, forKey: .supportAppUserFinish)
        payTypes = try c.decode([Int].self, forKey: .payTypes)
    }
}

public struct LaundryDeviceMode: Decodable, Identifiable, Sendable {
    public var id: String { skuID }
    public let skuID: String
    public let name: String
    public let feature: String?
    /// Server display price, preserved without binary floating-point conversion.
    public let price: String
    public let discountPrice: String?
    public let vipDiscountPrice: String?
    public let unit: String?
    public let stockState: Int?

    private enum CodingKeys: String, CodingKey {
        case skuID = "skuId", name, feature, price, discountPrice, vipDiscountPrice, unit, stockState
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        skuID = try c.laundryID(forKey: .skuID)
        name = try c.decode(String.self, forKey: .name)
        feature = try c.decodeIfPresent(String.self, forKey: .feature)
        price = try c.laundryPrice(forKey: .price)
        discountPrice = try c.optionalLaundryPrice(forKey: .discountPrice)
        vipDiscountPrice = try c.optionalLaundryPrice(forKey: .vipDiscountPrice)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        stockState = try c.decodeIfPresent(Int.self, forKey: .stockState)
    }
}

public struct LaundryDeviceOptions: Sendable {
    public let scannedDevice: LaundryScannedDevice
    public let device: LaundryDeviceDetails
    public let modes: [LaundryDeviceMode]
}

/// Campaigns are optional. No organization-specific promotion is silently selected.
public struct LaundryPromotion: Encodable, Sendable {
    public let assetID: String
    public let oldPromotionID: String?
    public let organizationID: String
    public let promotionID: String
    public let promotionType: String

    public init(organizationID: String, assetID: String = "0", oldPromotionID: String? = nil,
                promotionID: String = "0", promotionType: String = "4") {
        self.organizationID = organizationID
        self.assetID = assetID
        self.oldPromotionID = oldPromotionID
        self.promotionID = promotionID
        self.promotionType = promotionType
    }
    private enum CodingKeys: String, CodingKey {
        case assetID = "assetId", oldPromotionID = "oldPromotionId", organizationID = "orgId"
        case promotionID = "promotionId", promotionType
    }
}

public struct LaundryTrade: Decodable, Sendable {
    public let tradeType: Int?
    public let tradeNo: String
    public let orderID: String
    private enum CodingKeys: String, CodingKey { case tradeType, tradeNo, orderID = "orderId" }
}

/// A server-supplied payment identifier. Unknown identifiers retain their raw value.
public struct LaundryPaymentMethod: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init?(rawValue: Int) {
        guard rawValue >= 0 else { return nil }
        self.rawValue = rawValue
    }
    public static let alipayApp = LaundryPaymentMethod(rawValue: 13)!
}

/// Persist with the order to reuse the same payment method when resuming.
public struct LaundryPaymentBinding: Codable, Sendable {
    public let orderID: String
    public let method: LaundryPaymentMethod
}

public struct LaundryPayment: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let exist: Bool?
    public let messageID: String?
    public let gateway: String
    /// Pass directly to the host App's payment SDK; do not print or put into analytics.
    public let prepayParameters: String
    public var description: String { "LaundryPayment" }
    public var debugDescription: String { description }
    private enum CodingKeys: String, CodingKey {
        case exist, messageID = "messageId", gateway, prepayParameters = "prepayParam"
    }
}

public struct LaundryPreparedDeviceStart: Sendable {
    public let trade: LaundryTrade
    public let payment: LaundryPayment
    public let binding: LaundryPaymentBinding
}

/// An order already exists. Retry prepayment for this order, not trade creation.
public struct LaundryPaymentPreparationError: Error, Sendable, CustomStringConvertible, CustomDebugStringConvertible, LocalizedError {
    public let trade: LaundryTrade
    public let binding: LaundryPaymentBinding
    public let underlyingError: any Error
    public var description: String { "LaundryPaymentPreparationError" }
    public var debugDescription: String { description }

    public var errorDescription: String? {
        "订单已创建，但未能完成预支付准备。请先检查订单状态，避免重复下单。"
    }
}

private extension KeyedDecodingContainer {
    func laundryID(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        return String(try decode(Int64.self, forKey: key))
    }
    func optionalLaundryID(forKey key: Key) throws -> String? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try laundryID(forKey: key)
    }
    func laundryPrice(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        return NSDecimalNumber(decimal: try decode(Decimal.self, forKey: key)).stringValue
    }
    func optionalLaundryPrice(forKey key: Key) throws -> String? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try laundryPrice(forKey: key)
    }
}
