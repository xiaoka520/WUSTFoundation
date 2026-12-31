import Foundation
public enum ShowerPaymentError: Error, Sendable, LocalizedError {
    case invalidOrder
    case invalidCashierParameters
    public var errorDescription: String? {
        switch self {
        case .invalidOrder: "淋浴订单信息无效。"
        case .invalidCashierParameters: "淋浴收银台参数无效，请先核对订单状态。"
        }
    }
}
public struct ShowerSettlement: Decodable, Sendable {
    public let orderID: String?
    public let orderStatus: Int?
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        orderID = try fields.optionalLaundryID(forKey: .orderID)
        if fields.contains(.orderStatus), try !fields.decodeNil(forKey: .orderStatus) {
            orderStatus = try fields.laundryInteger(forKey: .orderStatus)
        } else { orderStatus = nil }
    }
    public var isPaid: Bool { orderStatus == 2 || orderStatus == 3 }
    private enum CodingKeys: String, CodingKey { case orderID = "orderId", orderStatus }
}
public struct CampusCardPayment: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let orderID: String
    public let cashierURL: URL
    public var description: String { "CampusCardPayment" }
    public var debugDescription: String { description }
}
public struct ShowerPaymentService: Sendable {
    public static let payType = 1501
    private let api: LaundryAPI
    private let orders: LaundryOrderService
    public init() { api = LaundryAPI(profile: .safari); orders = LaundryOrderService() }
    public init(session: URLSession) {
        api = LaundryAPI(profile: .safari, session: session)
        orders = LaundryOrderService(session: session)
    }
    public func createSettlement(preOrderNo: String, credential: LaundryCredential) async throws -> ShowerSettlement {
        do {
            return try await LaundryMutations.shared.perform(.order(preOrderNo), for: credential) {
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
    public func prepareCampusCardPayment(orderID: String, credential: LaundryCredential) async throws -> CampusCardPayment {
        do {
            return try await LaundryMutations.shared.perform(.order(orderID), for: credential) {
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
                else if let value = json[key] as? NSNumber { fields[key] = value.stringValue }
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
              fields["txamt"]!.range(of: #"\A[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil,
              let amount = Decimal(string: fields["txamt"]!, locale: Locale(identifier: "en_US_POSIX")), !amount.isNaN, amount >= 0 else {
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
