import Foundation
/// 结算订单或收银台参数无效。
public enum ShowerPaymentError: Error, Sendable, LocalizedError {
    /// 淋浴订单信息无效。
    case invalidOrder
    /// 淋浴收银台参数无效，请先核对订单状态。
    case invalidCashierParameters
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidOrder: "淋浴订单信息无效。"
        case .invalidCashierParameters: "淋浴收银台参数无效，请先核对订单状态。"
        }
    }
}
/// 结算生成的订单号和服务端状态。
public struct ShowerSettlement: Decodable, Sendable {
    /// 原订单标识，查询状态时应原样传回。
    public let orderID: String?
    /// 服务端原始订单状态码。
    public let orderStatus: Int?
    /// 解码预订单结算后的正式订单号和状态码。
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        orderID = try fields.optionalLaundryID(forKey: .orderID)
        if fields.contains(.orderStatus), try !fields.decodeNil(forKey: .orderStatus) {
            orderStatus = try fields.laundryInteger(forKey: .orderStatus)
        } else { orderStatus = nil }
    }
    /// 订单是否已确认付款。
    public var isPaid: Bool { orderStatus == 2 || orderStatus == 3 }
    private enum CodingKeys: String, CodingKey { case orderID = "orderId", orderStatus }
}
/// 原订单对应的一卡通收银台入口，不能据此判断是否支付成功。
public struct CampusCardPayment: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// 原订单标识，查询状态时应原样传回。
    public let orderID: String
    /// 当前交易的收银台链接，禁止写入日志。
    public let cashierURL: URL
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "CampusCardPayment" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
}
/// 创建结算、准备收银台及查询原订单。
public struct ShowerPaymentService: Sendable {
    /// 选用的支付类型代码。
    public static let payType = 1501
    private let api: LaundryAPI
    private let orders: LaundryOrderService
    /// 创建用于核对结算和准备付款的服务。
    public init() { api = LaundryAPI(profile: .safari); orders = LaundryOrderService() }
    /// 使用调用方提供的网络会话，后续请求沿用该会话的配置。
    public init(session: URLSession) {
        api = LaundryAPI(profile: .safari, session: session)
        orders = LaundryOrderService(session: session)
    }
    /// 按原预订单创建结算。保留返回的正式订单号用于后续查询。
    public func createSettlement(preOrderNo: String, credential: LaundryCredential) async throws -> ShowerSettlement {
        do {
            return try await DeviceMutations.shared.perform(.order(preOrderNo), for: credential) {
                try await createSettlementCore(preOrderNo: preOrderNo, credential: credential)
            }
        }
        catch { throw WUSTOperation.showerPayment.outward(error) }
    }

    func createSettlementCore(preOrderNo: String, credential: LaundryCredential) async throws -> ShowerSettlement {
        try Self.validate(preOrderNo)
        let result: ShowerSettlement = try await post("order/afterPay/creating", fields: ["orderNo": preOrderNo], credential: credential)
        if let id = result.orderID, id.isEmpty { throw WUSTOperation.showerPayment.issue(.format, "orderID") }
        return result
    }
    /// 以正式订单号准备收银台参数。调用成功不代表已完成付款。
    public func prepareCampusCardPayment(orderID: String, credential: LaundryCredential) async throws -> CampusCardPayment {
        do {
            return try await DeviceMutations.shared.perform(.order(orderID), for: credential) {
                try await prepareCampusCardPaymentCore(orderID: orderID, credential: credential)
            }
        }
        catch { throw WUSTOperation.showerPayment.outward(error) }
    }

    func prepareCampusCardPaymentCore(orderID: String, credential: LaundryCredential) async throws -> CampusCardPayment {
        try Self.validate(orderID)
        let result: LaundryPayment = try await post("pay/unify/prePay", fields: ["orderNo": orderID, "payType": String(Self.payType)], credential: credential)
        return CampusCardPayment(orderID: orderID, cashierURL: try Self.cashierURL(parameters: result.prepayParameters))
    }
    /// 查询原订单状态。可用于中断后恢复，不会重新提交支付。
    public func fetchPaymentStatus(orderID: String, credential: LaundryCredential) async throws -> LaundryOrderSnapshot {
        do { return try await fetchPaymentStatusCore(orderID: orderID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchPaymentStatusCore(orderID: String, credential: LaundryCredential) async throws -> LaundryOrderSnapshot {
        try Self.validate(orderID)
        return try await orders.fetchOrderDetail(orderID: orderID, credential: credential)
    }
    static func cashierURL(parameters: String) throws -> URL {
        var fields: [String: String] = [:]
        if let json = try? JSONSerialization.jsonObject(with: Data(parameters.utf8)) as? [String: Any] {
            for key in ["vcode", "txamt", "journo", "payResultUrl", "aliuserid", "page", "query"] {
                if let value = json[key] as? String { fields[key] = value }
                else if let value = json[key] as? NSNumber {
                    guard CFGetTypeID(value) != CFBooleanGetTypeID() else { throw ShowerPaymentError.invalidCashierParameters }
                    fields[key] = value.stringValue
                }
            }
        } else if let url = URLComponents(string: parameters), url.scheme == "https", url.host == DeviceHosts.laundryWeb, url.user == nil, url.password == nil, (url.port ?? 443) == 443 {
            var items = url.queryItems ?? []
            if let fragment = url.fragment, let split = fragment.firstIndex(of: "?") {
                items += URLComponents(string: "?" + fragment[fragment.index(after: split)...])?.queryItems ?? []
            }
            for item in items where ["vcode", "txamt", "journo", "payResultUrl", "aliuserid", "page", "query"].contains(item.name) {
                guard fields[item.name] == nil else { throw ShowerPaymentError.invalidCashierParameters }
                fields[item.name] = item.value
            }
        }
        guard ["vcode", "txamt", "journo", "payResultUrl"].allSatisfy({ fields[$0]?.isEmpty == false }),
              let raw = fields["txamt"], !raw.hasPrefix("-"), let amount = JSONScalar.decimal(raw), amount >= 0 else {
            throw ShowerPaymentError.invalidCashierParameters
        }
        var url = URLComponents(string: "https://\(DeviceHosts.laundryWeb)/pages/pay/campusEpayCashier/campusEpayCashier")!
        url.queryItems = fields.keys.sorted().map { URLQueryItem(name: $0, value: fields[$0]) }
        guard let result = url.url else { throw ShowerPaymentError.invalidCashierParameters }
        return result
    }
    private static func validate(_ order: String) throws {
        guard !order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, order.utf8.count <= 256,
              !order.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw ShowerPaymentError.invalidOrder }
    }
    private func post<T: Decodable>(_ path: String, fields: [String: String], credential: LaundryCredential) async throws -> T {
        guard !credential.token.isEmpty else { throw LaundryAuthError.loginRequired }
        try Task.checkCancellation()
        var fields = fields
        fields["token"] = credential.token
        do {
            guard let result: T = try await api.post(path, fields: fields) else { throw WUSTOperation.showerPayment.issue(.missing, "data") }
            return result
        } catch LaundryQueryError.rejected(2) { throw LaundryAuthError.loginRequired }
    }
}
