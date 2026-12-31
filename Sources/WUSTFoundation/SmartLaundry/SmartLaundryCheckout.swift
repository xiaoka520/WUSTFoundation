import Foundation
public struct SmartLaundryProgram: Identifiable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let minutes: Int?
    public let priceFen: Int
}
public struct SmartLaundryWasher: Sendable {
    public let deviceID: String
    public let deviceNo: String
    public let storeID: String
    public let storeName: String
    public let deviceTypeID: Int
    public let programs: [SmartLaundryProgram]
    public let canOrder: Bool
    public let reason: String?
    public let existingOrderID: String?
    let bluetooth: WasherTarget?
    public var supportsBluetoothStart: Bool { bluetooth != nil }
}
public struct SmartLaundryBill: Sendable {
    public let orderID: String
    public let amountFen: Int
    public let paid: Bool
    public let programID: Int?
    public let pending: Bool
    public var canPayDirectly: Bool { channel != nil }
    /// 账单有效但付款方式查询失败时保留原因。可继续查询或取消原订单。
    /// 为空且无法直接付款时，表示没有可用的直接付款渠道或无需支付。
    public let paymentMethodFailure: WUSTFailure?
    fileprivate let channel: String?
    public let statusRemark: String?
    public let orderNumber: String?
    fileprivate let deviceID: String
    fileprivate let branch: Int?
}
public enum SmartLaundryWalletAction: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case openCashier(String)
    case openWalletURL(URL)
    case checkStatus
    public var description: String { "SmartLaundryWalletAction(<redacted>)" }
    public var debugDescription: String { description }
}
public enum SmartLaundryCheckoutError: Error, LocalizedError {
    case invalidCode, unsupported, mismatch, unavailable, uncertain
    public var errorDescription: String? {
        switch self {
        case .invalidCode: "请扫描洗衣机机身二维码。"
        case .unsupported: "该设备或模式需要在自助洗衣官方应用中操作。"
        case .mismatch: "订单信息已变化，请先核对自助洗衣订单。"
        case .unavailable: "请在对应的洗衣小程序中查看订单。"
        case .uncertain: "操作结果未确认，请先查询订单，勿重复下单或付款。"
        }
    }
}
extension SmartLaundryDiscovery {
    public static func washerQRCode(from candidates: [String]) throws -> String {
        do { return try washerQRCodeCore(from: candidates) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    static func washerQRCodeCore(from candidates: [String]) throws -> String {
        let codes = Set(candidates.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isWasherLink))
        guard codes.count == 1, let code = codes.first else { throw SmartLaundryCheckoutError.invalidCode }
        return code
    }
    private static func isWasherLink(_ raw: String) -> Bool {
        guard let url = URLComponents(string: raw), ["http", "https"].contains(url.scheme?.lowercased()),
              url.user == nil, url.password == nil, url.port == nil,
              let items = url.queryItems else { return false }
        switch (url.host?.lowercased(), url.path) {
        case (DeviceHosts.washerLink, "/u_download.html"):
            return items.contains { $0.name == "type" && $0.value?.lowercased() == DeviceHosts.washerType.lowercased() }
                && items.contains { $0.name == "uuid" && $0.value?.isEmpty == false }
        case (DeviceHosts.washerCode, "/ucqrc/index.html"):
            guard url.scheme?.lowercased() == "https", url.fragment == nil,
                  items.count == 1, items[0].name == "cd", let cd = items[0].value else { return false }
            return !cd.isEmpty && cd.utf8.allSatisfy { (48...57).contains($0) }
        default:
            return false
        }
    }
    public func scanWasher(qrCode: String, credential: SmartLaundryCredential) async throws -> SmartLaundryWasher {
        do { return try await scanWasherCore(qrCode: qrCode, credential: credential) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    func scanWasherCore(qrCode: String, credential: SmartLaundryCredential) async throws -> SmartLaundryWasher {
        let raw = try Self.washerQRCode(from: [qrCode])
        let scan = try await request("devices/scanWasherCode", credential: credential, body: ["qrCode": raw])
        guard let result = (scan["data"] as? Object)?["result"] as? Object,
              let id = orderField(result["deviceId"]) else { throw WUSTOperation.laundryDiscovery.issue(.missing, "deviceId") }
        let response = try await request("app/washer/devices/program/info", query: ["deviceId": id], credential: credential)
        guard let data = response["data"] as? Object, orderField(data["deviceId"]) == id,
              let no = orderField(data["deviceNo"]), let storeID = orderField(data["storeId"]),
              let name = orderField(data["storeName"]), let type = integer(data["deviceTypeId"]),
              let modes = data["deviceWashModel"] as? [Object] else { throw WUSTOperation.laundryDiscovery.issue(.type, "deviceWashModel") }
        guard [1, 2, 8, 9, 11, 12].contains(type),
              allowsWhenFalse(data["isForceDetergent"]), allowsWhenFalse(data["isForceDisinfectant"]) else {
            throw SmartLaundryCheckoutError.unsupported
        }
        let programs = try parsePrograms(modes)
        if let raw = result["orderId"], !(raw is NSNull), orderField(raw) == nil {
            throw WUSTOperation.laundryDiscovery.badField(raw, "orderId", expected: String.self)
        }
        let existing = orderField(result["orderId"]).flatMap { $0 == "0" ? nil : $0 }
        return SmartLaundryWasher(deviceID: id, deviceNo: no, storeID: storeID, storeName: name, deviceTypeID: type,
                           programs: programs, canOrder: boolean(result["createOrderEnabled"]) == true && existing == nil,
                           reason: result["reason"] as? String, existingOrderID: existing,
                           bluetooth: WasherTarget(scan: result, program: data, api: self))
    }
    func parsePrograms(_ modes: [Object]) throws -> [SmartLaundryProgram] {
        var ids = Set<Int>()
        let operation = WUSTOperation.laundryDiscovery
        return try modes.compactMap { mode in
            if let hidden = mode["hide"] {
                guard let flag = boolean(hidden) else { throw operation.badField(hidden, "hide", expected: String.self) }
                if flag { return nil }
            }
            guard let key = integer(mode["workModelId"]), key > 0 else {
                throw operation.badField(mode["workModelId"], "workModelId", expected: Int.self)
            }
            guard ids.insert(key).inserted else { throw operation.issue(.inconsistent, "workModelId") }
            guard let label = orderField(mode["workModelName"]) else {
                throw operation.badField(mode["workModelName"], "workModelName", expected: String.self)
            }
            guard var price = integer(mode["basePrice"]), price >= 0 else {
                throw operation.badField(mode["basePrice"], "basePrice", expected: Int.self)
            }
            if let raw = mode["promotionPrice"], !(raw is NSNull) {
                guard let promo = integer(raw), promo >= 0 else {
                    throw operation.badField(raw, "promotionPrice", expected: String.self)
                }
                if promo > 0 { price = promo }
            }
            return SmartLaundryProgram(id: key, name: label,
                minutes: integer(mode["time"]).flatMap { $0 > 0 ? $0 : nil }, priceFen: price)
        }
    }

    // Absent restrictions are optional. An unrecognized restriction cannot authorize a payment.
    private func allowsWhenFalse(_ value: Any?) -> Bool {
        value == nil || boolean(value) == false
    }
    /// 创建订单。同一凭证对同一设备的并发下单会被拒绝。结果未知时先查订单。
    public func createWasherOrder(washer: SmartLaundryWasher, program: SmartLaundryProgram,
                                  credential: SmartLaundryCredential) async throws -> String {
        do {
            return try await LaundryMutations.shared.perform(.device(washer.deviceID), for: credential) {
                try await createWasherOrderCore(washer: washer, program: program, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    func createWasherOrderCore(washer: SmartLaundryWasher, program: SmartLaundryProgram,
                                  credential: SmartLaundryCredential) async throws -> String {
        guard washer.canOrder, washer.programs.contains(program) else { throw SmartLaundryError.invalidInput }
        let response = try await request("orders/create", credential: credential, body: [
            "type": 1, "deviceTypeId": washer.deviceTypeID, "deviceId": washer.deviceID,
            "deviceWashModelId": program.id, "storeId": washer.storeID, "additionParams": Object()
        ])
        let data = response["data"] as? Object
        guard let id = orderField(data?["orderId"] ?? data?["id"] ?? response["data"]), id != "0" else {
            throw SmartLaundryCheckoutError.uncertain
        }
        return id
    }
    public func fetchBill(orderID: String, washer: SmartLaundryWasher, credential: SmartLaundryCredential) async throws -> SmartLaundryBill {
        do { return try await fetchBillCore(orderID: orderID, washer: washer, credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func fetchBillCore(orderID: String, washer: SmartLaundryWasher, credential: SmartLaundryCredential) async throws -> SmartLaundryBill {
        let data = try await orderDetail(id: orderID, credential: credential, includePrice: true)
        guard orderField(data["deviceId"]) == washer.deviceID,
              let paid = integer(data["payFlag"]), [0,1].contains(paid),
              let fen = amountFen(data["payPrice"]) else { throw SmartLaundryCheckoutError.mismatch }
        let pending = isPending(data)
        var methodFailure: WUSTFailure?
        var selectedChannel: String?
        var branch: Int?
        if pending && fen > 0 {
            do {
                let options = try await request("payment/methods", query: ["orderId": orderID, "include": "alipay"],
                                                credential: credential)
                let data = try WUSTOperation.laundryOrder.required(options, "data", as: Object.self)
                guard let channels = data["channels"] as? [Object] else {
                    throw WUSTOperation.laundryOrder.badField(data["channels"], "data.channels", expected: [Object].self)
                }
                for option in channels {
                    guard let name = option["channel"] as? String, !name.isEmpty else {
                        throw WUSTOperation.laundryOrder.badField(option["channel"], "data.channels.channel", expected: String.self)
                    }
                    guard name == "alipay" || name == "alipayF2F" else { continue }
                    for key in ["needUpgrade", "needOAuth", "jumpToAliMini"] {
                        if let flag = option[key], boolean(flag) == nil {
                            throw WUSTOperation.laundryOrder.badField(flag, "data.channels.flag", expected: String.self)
                        }
                    }
                }
                let eligible = channels.filter { allowsWhenFalse($0["needUpgrade"]) && allowsWhenFalse($0["needOAuth"]) }
                let channel = eligible.first { $0["channel"] as? String == "alipay" && allowsWhenFalse($0["jumpToAliMini"]) }
                    ?? eligible.first { $0["channel"] as? String == "alipayF2F" }
                if let value = channel?["branchType"] {
                    guard let number = integer(value) else {
                        throw WUSTOperation.laundryOrder.badField(value, "data.channels.branchType", expected: String.self)
                    }
                    branch = number
                }
                selectedChannel = channel?["channel"] as? String
            } catch SmartLaundryError.loginRequired { throw SmartLaundryError.loginRequired }
            catch {
                let failure = WUSTOperation.laundryOrder.outward(error)
                guard let reason = failure as? WUSTFailure else { throw failure }
                methodFailure = reason
            }
        }
        return SmartLaundryBill(orderID: orderID, amountFen: fen, paid: paid == 1,
                         programID: integer(data["deviceWashModelId"]), pending: pending,
                         paymentMethodFailure: methodFailure, channel: selectedChannel,
                         statusRemark: orderField(data["statusRemark"]), orderNumber: orderField(data["orderNo"]),
                         deviceID: washer.deviceID, branch: branch)
    }
    private func isPending(_ data: Object) -> Bool {
        guard let status = integer(data["status"]) else { return false }
        return (status == 10 || status == 17) && integer(data["payFlag"]) == 0
    }
    /// 复核并取消待支付订单。与同一订单上的付款和启动操作互斥。
    public func cancelWasherOrder(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws {
        do {
            return try await LaundryMutations.shared.perform(.order(bill.orderID), for: credential) {
                try await cancelWasherOrderCore(bill: bill, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    func cancelWasherOrderCore(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws {
        guard bill.pending else { throw SmartLaundryError.invalidInput }
        let id = bill.orderID
        let detail = try await orderDetail(id: id, credential: credential)
        guard isPending(detail), orderField(detail["deviceId"]) == bill.deviceID else {
            throw SmartLaundryCheckoutError.mismatch
        }
        try Task.checkCancellation()
        _ = try await request("orders/\(id)/cancel", credential: credential, body: ["orderId": id])
        let result = try await orderDetail(id: id, credential: credential)
        guard orderField(result["deviceId"]) == bill.deviceID, integer(result["status"]) == 53 else {
            throw SmartLaundryCheckoutError.uncertain
        }
    }
    private func amountFen(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        guard let text = (value as? String) ?? (value as? NSNumber)?.stringValue, text.utf8.count <= 24,
              text.range(of: #"^[0-9]+(\.[0-9]{1,2})?\z"#, options: .regularExpression) != nil,
              let yuan = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return Int(NSDecimalNumber(decimal: yuan * 100).stringValue)
    }
    /// 重新核对订单和金额。收到 checkStatus 时只查询原订单，避免重复付款。
    public func prepareWalletPayment(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws -> SmartLaundryWalletAction {
        do {
            return try await LaundryMutations.shared.perform(.order(bill.orderID), for: credential) {
                try await prepareWalletPaymentCore(bill: bill, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    func prepareWalletPaymentCore(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws -> SmartLaundryWalletAction {
        if let failure = bill.paymentMethodFailure { throw failure }
        guard let channel = bill.channel else { throw SmartLaundryCheckoutError.unavailable }
        // A bill may have stayed open while another device completed or cancelled it.
        let current = try await orderDetail(id: bill.orderID, credential: credential, includePrice: true)
        guard orderField(current["deviceId"]) == bill.deviceID,
              orderField(current["orderNo"]) == bill.orderNumber,
              integer(current["deviceWashModelId"]) == bill.programID,
              amountFen(current["payPrice"]) == bill.amountFen else { throw SmartLaundryCheckoutError.mismatch }
        guard isPending(current) else { return .checkStatus }
        try Task.checkCancellation()
        var query = ["orderId": bill.orderID, "channel": channel, "payVersion": "1"]
        if channel == "alipayF2F" { query["alipayF2FNoAds"] = "true" }
        if let branch = bill.branch { query["branchType"] = String(branch) }
        let result: Object
        do { result = try await request("payment/arguments", query: query, credential: credential) }
        catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
            try Task.checkCancellation()
            return .checkStatus
        }
        guard let data = result["data"] as? Object else { throw SmartLaundryCheckoutError.uncertain }
        if !allowsWhenFalse(data["skipPay"]) || !allowsWhenFalse(data["jumpToQuery"]) { return .checkStatus }
        if channel == "alipayF2F" {
            guard let raw = data["url"] as? String, let url = washerCashier(raw, bill: bill) else {
                throw SmartLaundryCheckoutError.mismatch
            }
            return .openWalletURL(url)
        }
        guard let info = ((data["payInfo"] as? Object)?["orderInfo"] ?? data["orderInfo"]) as? String,
              !info.isEmpty, let fields = URLComponents(string: "?" + info)?.queryItems,
              Set(fields.map { $0.name.lowercased() }).count == fields.count,
              fields.contains(where: { $0.name == "sign" && $0.value?.isEmpty == false }),
              let json = fields.first(where: { $0.name == "biz_content" })?.value,
              let business = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object,
              amountFen(business["total_amount"]) == bill.amountFen else { throw SmartLaundryCheckoutError.mismatch }
        return .openCashier(info)
    }
    private func washerCashier(_ raw: String, bill: SmartLaundryBill) -> URL? {
        func parts(_ text: String?, scheme: String = "https", host: String, path: String) -> URLComponents? {
            guard let text, let url = URLComponents(string: text),
                  url.scheme == scheme, url.host == host, url.percentEncodedPath == path,
                  url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return nil }
            let items = url.queryItems ?? []
            guard Set(items.map { $0.name.lowercased() }).count == items.count else { return nil }
            for item in items where ["amount", "totalamount", "total_amount"].contains(item.name.lowercased()) {
                guard amountFen(item.value) == bill.amountFen else { return nil }
            }
            return url
        }
        func value(_ url: URLComponents, _ name: String) -> String? {
            url.queryItems?.first { $0.name == name }?.value
        }
        guard let outer = parts(raw, scheme: "alipays", host: "platformapi", path: "/startApp"),
              value(outer, "appId") == "20000042", value(outer, "actionType") == "WebView",
              value(outer, "followType") == "PUBLIC",
              let auth = parts(value(outer, "url"), host: DeviceHosts.walletAuthorization, path: "/oauth2/publicAppAuthorize.htm"),
              value(auth, "orderId") == bill.orderID, value(auth, "deviceId") == bill.deviceID,
              let number = bill.orderNumber, value(auth, "orderNo") == number,
              let back = parts(value(auth, "redirect_uri"), host: DeviceHosts.washerCallback, path: "/static/commonWasher/index.html"),
              back.query == nil else { return nil }
        return outer.url
    }
    public func isPaymentConfirmed(orderID: String, credential: SmartLaundryCredential) async throws -> Bool {
        do { return try await isPaymentConfirmedCore(orderID: orderID, credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func isPaymentConfirmedCore(orderID: String, credential: SmartLaundryCredential) async throws -> Bool {
        guard !orderID.isEmpty, orderID.utf8.allSatisfy({ (48...57).contains($0) }) else { throw SmartLaundryError.invalidInput }
        let result = try await request("app/payment/\(orderID)/lastPayStatus", credential: credential)
        guard let status = integer((result["data"] as? Object)?["status"]) else { throw WUSTOperation.laundryOrder.badField((result["data"] as? Object)?["status"], "data.status", expected: Int.self) }
        return status == 3
    }
}
