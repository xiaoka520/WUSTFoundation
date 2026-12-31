import Foundation
/// 从二维码解析出的设备标识和门店信息。
public struct LaundryScannedDevice: Decodable, Identifiable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 门店标识。
    public let shopID: String?
    /// 服务端类别代码。
    public let categoryCode: String?
    /// 类别的展示名称。
    public let categoryName: String?
    /// 服务使用的类型信息。
    public let type: String?
    /// 服务是否要求跳转钱包。
    public let jumpToWallet: Bool?
    private enum CodingKeys: String, CodingKey {
        case id, shopID = "shopId", categoryCode, categoryName, type, jumpToWallet = "jumpToAlipayFlag"
    }
    /// 从扫码响应中提取设备、门店和跳转选项。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.laundryID(forKey: .id)
        shopID = try c.optionalLaundryID(forKey: .shopID)
        categoryCode = try c.decodeIfPresent(String.self, forKey: .categoryCode)
        categoryName = try c.decodeIfPresent(String.self, forKey: .categoryName)
        type = try c.optionalLaundryID(forKey: .type)
        jumpToWallet = try c.optionalFlag(forKey: .jumpToWallet)
    }
}
/// 设备所属机构、销售状态和服务支持的支付类型。
public struct LaundryDeviceDetails: Decodable, Identifiable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public var id: String { goodsID }
    /// 设备对应的商品标识。
    public let goodsID: String
    /// 供界面展示的名称。
    public let name: String
    /// 设备所属机构标识。
    public let organizationID: String
    /// 设备所属机构名称。
    public let organizationName: String?
    /// 服务端类别代码。
    public let categoryCode: String?
    /// 平台中的设备标识。
    public let deviceID: String?
    /// 设备使用的通信方式。
    public let communication: String?
    /// 设备品牌名称。
    public let brandName: String?
    /// 服务返回的销售状态原值。
    public let soldState: Int?
    /// 服务是否允许用户在应用中结束此次操作。
    public let supportAppUserFinish: Bool?
    /// 当前设备支持的支付类型代码。
    public let payTypes: [Int]
    private enum CodingKeys: String, CodingKey {
        case goodsID = "goodsId", name, organizationID = "orgId", organizationName = "orgName"
        case categoryCode, deviceID = "deviceId", communication, brandName, soldState, payTypes, supportAppUserFinish
    }
    /// 解码设备标识及支持的原始付款方式代码。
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
        soldState = try c.optionalInteger(forKey: .soldState)
        supportAppUserFinish = try c.optionalFlag(forKey: .supportAppUserFinish)
        payTypes = try c.decode([FlexibleInteger].self, forKey: .payTypes).map(\.value)
    }
}
/// 可选设备程序及服务端返回的各类价格。
public struct LaundryDeviceMode: Decodable, Identifiable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public var id: String { skuID }
    /// 设备程序对应的商品规格标识。
    public let skuID: String
    /// 供界面展示的名称。
    public let name: String
    /// 程序功能说明。
    public let feature: String?
    /// 服务返回的标价。
    public let price: String
    /// 服务返回的优惠价原文，单位同标价。
    public let discountPrice: String?
    /// 服务返回的会员价原文。
    public let vipDiscountPrice: String?
    /// 服务返回的计量单位。
    public let unit: String?
    /// 服务返回的库存状态码。
    public let stockState: Int?
    private enum CodingKeys: String, CodingKey {
        case skuID = "skuId", name, feature, price, discountPrice, vipDiscountPrice, unit, stockState
    }
    /// 读取程序标识和价格，拒绝无法完整解析的金额。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        skuID = try c.laundryID(forKey: .skuID)
        name = try c.decode(String.self, forKey: .name)
        feature = try c.decodeIfPresent(String.self, forKey: .feature)
        price = try c.laundryPrice(forKey: .price)
        discountPrice = try c.optionalLaundryPrice(forKey: .discountPrice)
        vipDiscountPrice = try c.optionalLaundryPrice(forKey: .vipDiscountPrice)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        stockState = try c.optionalInteger(forKey: .stockState)
    }
}
/// 扫码结果、设备详情和可选程序的组合。
public struct LaundryDeviceOptions: Sendable {
    /// 从二维码识别出的设备。
    public let scannedDevice: LaundryScannedDevice
    /// 本次操作对应的设备。
    public let device: LaundryDeviceDetails
    /// 当前设备可选的使用模式。
    public let modes: [LaundryDeviceMode]
}
/// 创建订单时需要一并提交的优惠标识。
public struct LaundryPromotion: Encodable, Sendable {
    /// 优惠资产标识。
    public let assetID: String
    /// 优惠替换前关联的活动标识。
    public let oldPromotionID: String?
    /// 设备所属机构标识。
    public let organizationID: String
    /// 参与的优惠活动标识。
    public let promotionID: String
    /// 优惠活动的类型代码。
    public let promotionType: String
    /// 使用本次交易的机构、资产和优惠标识构造优惠参数。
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
/// 设备交易的交易号、订单号和交易类型。
public struct LaundryTrade: Decodable, Sendable {
    /// 服务端的交易类型。
    public let tradeType: Int?
    /// 支付交易号，需与业务订单号区分。
    public let tradeNo: String
    /// 原订单标识，查询状态时应原样传回。
    public let orderID: String
    private enum CodingKeys: String, CodingKey { case tradeType, tradeNo, orderID = "orderId" }
}
/// 按服务端原始代码区分的支付方式。
public struct LaundryPaymentMethod: RawRepresentable, Codable, Hashable, Sendable {
    /// 与原服务交互时使用的原始值。
    public let rawValue: Int
    /// 从原始支付代码构造付款方式，无法表示时返回空值。
    public init?(rawValue: Int) {
        guard rawValue >= 0 else { return nil }
        self.rawValue = rawValue
    }
    /// 处理支付的目标钱包应用。
    public static let walletApp = LaundryPaymentMethod(rawValue: 13)!
}
/// 绑定原订单和支付方式，供后续核对或恢复支付。
public struct LaundryPaymentBinding: Codable, Sendable, Equatable, CustomDebugStringConvertible {
    /// 供调试器展示的文本表示。
    public var debugDescription: String { "LaundryPaymentBinding(<redacted>)" }
    /// 原订单标识，查询状态时应原样传回。
    public let orderID: String
    /// 当前选用的方式。
    public let method: LaundryPaymentMethod
}
/// 当前订单的支付网关信息和预支付参数，避免写入日志。
public struct LaundryPayment: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// 服务返回的既有记录标记。
    public let exist: Bool?
    /// 本次交易的消息标识。
    public let messageID: String?
    /// 本次支付使用的网关。
    public let gateway: String
    /// 支付平台的预支付参数，禁止写入日志。
    public let prepayParameters: String
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "LaundryPayment" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
    private enum CodingKeys: String, CodingKey {
        case exist, messageID = "messageId", gateway, prepayParameters = "prepayParam"
    }
}
/// 已创建交易及为该交易准备的支付信息。
public struct LaundryPreparedDeviceStart: Sendable {
    /// 本次支付对应的交易。
    public let trade: LaundryTrade
    /// 当前交易关联的支付信息。
    public let payment: LaundryPayment
    /// 当前操作关联的绑定信息，禁止写入日志。
    public let binding: LaundryPaymentBinding
}
/// 已建单但支付准备失败。请使用原订单核实结果。
public struct LaundryPaymentPreparationError: Error, Sendable, CustomStringConvertible, CustomDebugStringConvertible, LocalizedError {
    /// 本次支付对应的交易。
    public let trade: LaundryTrade
    /// 当前操作关联的绑定信息，禁止写入日志。
    public let binding: LaundryPaymentBinding
    /// 导致本次失败的底层错误，仅供本地处理。
    public let underlyingError: any Error
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "LaundryPaymentPreparationError" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        "订单已创建，但未能完成预支付准备。请先检查订单状态，避免重复下单。"
    }
}
extension KeyedDecodingContainer {
    func laundryID(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        return String(try decode(Int64.self, forKey: key))
    }
    func optionalLaundryID(forKey key: Key) throws -> String? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try laundryID(forKey: key)
    }
    func laundryPrice(forKey key: Key) throws -> String {
        let raw: String
        if let value = try? decode(String.self, forKey: key) { raw = value }
        else { raw = NSDecimalNumber(decimal: try decode(Decimal.self, forKey: key)).stringValue }
        guard let number = JSONScalar.decimal(raw), number >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid price")
        }
        return raw
    }
    func optionalLaundryPrice(forKey key: Key) throws -> String? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try laundryPrice(forKey: key)
    }
}
