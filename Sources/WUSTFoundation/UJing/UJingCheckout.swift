import Foundation

public struct UJingProgram: Identifiable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let minutes: Int?
    public let priceFen: Int
}

public struct UJingWasher: Sendable {
    public let deviceID: String
    public let deviceNo: String
    public let storeID: String
    public let storeName: String
    public let deviceTypeID: Int
    public let programs: [UJingProgram]
    public let canOrder: Bool
    public let reason: String?
    public let existingOrderID: String?
    let bluetooth: WasherTarget?
    public var supportsBluetoothStart: Bool { bluetooth != nil }
}

public struct UJingBill: Sendable {
    public let orderID: String
    public let amountFen: Int
    public let paid: Bool
    public let programID: Int?
    fileprivate let branch: Int?
}

public enum UJingAlipayAction: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case openCashier(String)
    case checkStatus
    public var description: String { "UJingAlipayAction(<redacted>)" }
    public var debugDescription: String { description }
}

public enum UJingCheckoutError: Error, LocalizedError {
    case invalidCode, unsupported, mismatch, unavailable, uncertain
    public var errorDescription: String? {
        switch self {
        case .invalidCode: "请扫描 U 净洗衣机机身二维码。"
        case .unsupported: "该设备或模式需要在 U 净官方应用中操作。"
        case .mismatch: "订单信息已变化，请先核对 U 净订单。"
        case .unavailable: "该订单暂不支持支付宝 App 支付，请在 U 净中查看。"
        case .uncertain: "操作结果未确认，请先查询订单，勿重复下单或付款。"
        }
    }
}

extension UJingDiscovery {
    public func scanWasher(qrCode: String, credential: UJingCredential) async throws -> UJingWasher {
        let raw = qrCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: raw), ["http","https"].contains(url.scheme?.lowercased()),
              url.host?.lowercased() == "app.littleswan.com", url.path == "/u_download.html",
              url.user == nil, url.password == nil, url.port == nil,
              let items = url.queryItems, items.contains(where: { $0.name == "type" && $0.value?.lowercased() == "ujing" }),
              items.contains(where: { $0.name == "uuid" && $0.value?.isEmpty == false }) else {
            throw UJingCheckoutError.invalidCode
        }
        let scan = try await request("devices/scanWasherCode", credential: credential, body: ["qrCode": raw])
        guard let result = (scan["data"] as? Object)?["result"] as? Object,
              let id = orderField(result["deviceId"]) else { throw UJingError.invalidResponse }
        let response = try await request("app/washer/devices/program/info", query: ["deviceId": id], credential: credential)
        guard let data = response["data"] as? Object, orderField(data["deviceId"]) == id,
              let no = orderField(data["deviceNo"]), let storeID = orderField(data["storeId"]),
              let name = orderField(data["storeName"]), let type = integer(data["deviceTypeId"]),
              let modes = data["deviceWashModel"] as? [Object] else { throw UJingError.invalidResponse }
        guard [1, 2, 8, 9, 11, 12].contains(type),
              !flag(data["isForceDetergent"]), !flag(data["isForceDisinfectant"]) else {
            throw UJingCheckoutError.unsupported
        }
        var ids = Set<Int>()
        let programs: [UJingProgram] = modes.compactMap { mode in
            guard !flag(mode["hide"]), let key = integer(mode["workModelId"]), key > 0,
                  let label = orderField(mode["workModelName"]), let price = integer(mode["basePrice"]),
                  price >= 0, ids.insert(key).inserted else { return nil }
            let promo = integer(mode["promotionPrice"]).flatMap { $0 > 0 ? $0 : nil }
            return UJingProgram(id: key, name: label, minutes: integer(mode["time"]).flatMap { $0 > 0 ? $0 : nil },
                                priceFen: promo ?? price)
        }
        let existing = orderField(result["orderId"]).flatMap { $0 == "0" ? nil : $0 }
        return UJingWasher(deviceID: id, deviceNo: no, storeID: storeID, storeName: name, deviceTypeID: type,
                           programs: programs, canOrder: flag(result["createOrderEnabled"]) && existing == nil,
                           reason: result["reason"] as? String, existingOrderID: existing,
                           bluetooth: WasherTarget(scan: result, program: data, api: self))
    }

    private func flag(_ value: Any?) -> Bool {
        (value as? Bool) == true || integer(value) == 1 || (value as? String)?.lowercased() == "true"
    }

    /// Submit once after confirmation. If transport fails, reconcile with the user's orders before retrying.
    public func createWasherOrder(washer: UJingWasher, program: UJingProgram,
                                  credential: UJingCredential) async throws -> String {
        guard washer.canOrder, washer.programs.contains(program) else { throw UJingError.invalidInput }
        let response = try await request("orders/create", credential: credential, body: [
            "type": 1, "deviceTypeId": washer.deviceTypeID, "deviceId": washer.deviceID,
            "deviceWashModelId": program.id, "storeId": washer.storeID, "additionParams": Object()
        ])
        let data = response["data"] as? Object
        guard let id = orderField(data?["orderId"] ?? data?["id"] ?? response["data"]), id != "0" else {
            throw UJingCheckoutError.uncertain
        }
        return id
    }

    public func fetchBill(orderID: String, washer: UJingWasher, credential: UJingCredential) async throws -> UJingBill {
        let data = try await orderDetail(id: orderID, credential: credential, includePrice: true)
        guard orderField(data["deviceId"]) == washer.deviceID,
              let paid = integer(data["payFlag"]), [0,1].contains(paid),
              let fen = amountFen(data["payPrice"]) else { throw UJingCheckoutError.mismatch }
        var branch: Int?
        if paid == 0 {
            let options = try await request("payment/methods", query: ["orderId": orderID, "include": "alipay"],
                                            credential: credential)
            guard let channels = (options["data"] as? Object)?["channels"] as? [Object],
                  let channel = channels.first(where: { $0["channel"] as? String == "alipay" }),
                  !flag(channel["needUpgrade"]), !flag(channel["needOAuth"]), !flag(channel["jumpToAliMini"]) else {
                throw UJingCheckoutError.unavailable
            }
            branch = integer(channel["branchType"])
        }
        return UJingBill(orderID: orderID, amountFen: fen, paid: paid == 1,
                         programID: integer(data["deviceWashModelId"]), branch: branch)
    }

    private func amountFen(_ value: Any?) -> Int? {
        guard let text = (value as? String) ?? (value as? NSNumber)?.stringValue,
              text.range(of: #"^[0-9]+(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let yuan = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return Int(NSDecimalNumber(decimal: yuan * 100).stringValue)
    }

    /// Potentially state-changing GET. Never prefetch, automatically retry or request signed deductions.
    public func prepareAlipay(bill: UJingBill, credential: UJingCredential) async throws -> UJingAlipayAction {
        guard !bill.paid, bill.amountFen > 0 else { throw UJingError.invalidInput }
        var query = ["orderId": bill.orderID, "channel": "alipay", "payVersion": "1"]
        if let branch = bill.branch { query["branchType"] = String(branch) }
        let result = try await request("payment/arguments", query: query, credential: credential)
        guard let data = result["data"] as? Object else { throw UJingCheckoutError.uncertain }
        if flag(data["skipPay"]) || flag(data["jumpToQuery"]) { return .checkStatus }
        guard let info = ((data["payInfo"] as? Object)?["orderInfo"] ?? data["orderInfo"]) as? String,
              !info.isEmpty, let fields = URLComponents(string: "?" + info)?.queryItems,
              fields.contains(where: { $0.name == "sign" && $0.value?.isEmpty == false }),
              let json = fields.first(where: { $0.name == "biz_content" })?.value,
              let business = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object,
              amountFen(business["total_amount"]) == bill.amountFen else { throw UJingCheckoutError.mismatch }
        return .openCashier(info)
    }

    public func isPaymentConfirmed(orderID: String, credential: UJingCredential) async throws -> Bool {
        guard !orderID.isEmpty, orderID.utf8.allSatisfy({ (48...57).contains($0) }) else { throw UJingError.invalidInput }
        let result = try await request("app/payment/\(orderID)/lastPayStatus", credential: credential)
        guard let status = integer((result["data"] as? Object)?["status"]) else { throw UJingError.invalidResponse }
        return status == 3
    }
}
