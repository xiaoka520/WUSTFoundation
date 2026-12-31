import Foundation
/// 设备程序、时长和以分为单位的价格。
public struct SmartLaundryProgram: Identifiable, Sendable, Equatable {
    /// 当前资源在所属业务范围内的标识。
    public let id: Int
    /// 供界面展示的名称。
    public let name: String
    /// 程序时长，单位为分钟。
    public let minutes: Int?
    /// 程序标价，单位为分。
    public let priceFen: Int
}
/// 扫码获得的设备、所属门店和可用程序。
public struct SmartLaundryWasher: Sendable {
    /// 平台中的设备标识。
    public let deviceID: String
    /// 供用户辨认设备的编号。
    public let deviceNo: String
    /// 设备所属门店标识。
    public let storeID: String
    /// 门店展示名称。
    public let storeName: String
    /// 设备类型标识。
    public let deviceTypeID: Int
    /// 该设备可供选择的程序。
    public let programs: [SmartLaundryProgram]
    /// 当前状态是否允许发起下单。
    public let canOrder: Bool
    /// 导致当前结果的具体原因。
    public let reason: String?
    /// 当前关联的已有订单号。
    public let existingOrderID: String?
    let bluetooth: WasherTarget?
    /// 该设备是否支持蓝牙启动。
    public var supportsBluetoothStart: Bool { bluetooth != nil }
}
/// 原订单的金额、所选程序及支付状态快照。
public struct SmartLaundryBill: Sendable {
    /// 原订单标识，查询状态时应原样传回。
    public let orderID: String
    /// 账单金额，单位为分。
    public let amountFen: Int
    /// 是否已确认支付。
    public let paid: Bool
    /// 订单选择的程序标识。
    public let programID: Int?
    /// 尚待处理的项目。
    public let pending: Bool
    /// 能否直接进入支付流程。
    public var canPayDirectly: Bool { channel != nil }
    /// 账单有效但付款方式查询失败时保留原因。可继续查询或取消原订单。
    /// 为空且无法直接付款时，表示没有可用的直接付款渠道或无需支付。
    public let paymentMethodFailure: WUSTFailure?
    fileprivate let channel: String?
    /// 服务提供的状态说明。
    public let statusRemark: String?
    /// 服务生成的订单编号。
    public let orderNumber: String?
    fileprivate let deviceID: String
    fileprivate let branch: Int?
}
/// 收银台跳转或原单复核指示，按返回分支决定下一步。
public enum SmartLaundryWalletAction: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// 使用当前交易参数打开收银台。
    case openCashier(String)
    /// 使用返回的链接打开钱包。
    case openWalletURL(URL)
    /// 先查询已有订单的支付状态。
    case checkStatus
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "SmartLaundryWalletAction(<redacted>)" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
}
/// 扫码、账单核对或支付确认失败的原因。
public enum SmartLaundryCheckoutError: Error, LocalizedError {
    /// 请扫描洗衣机机身二维码。
    case invalidCode
    /// 该设备或模式需要在自助洗衣官方应用中操作。
    case unsupported
    /// 订单信息已变化，请先核对自助洗衣订单。
    case mismatch
    /// 请在对应的洗衣小程序中查看订单。
    case unavailable
    /// 操作结果未确认，请先查询订单，勿重复下单或付款。
    case uncertain
    /// 供调用方展示的本地化错误说明。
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
    /// 在扫描候选中查找可用的洗衣设备码。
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
    /// 根据设备码查询设备及其可用程序，不创建订单。
    public func scanWasher(qrCode: String, credential: SmartLaundryCredential) async throws -> SmartLaundryWasher {
        do { return try await scanWasherCore(qrCode: qrCode, credential: credential) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    func scanWasherCore(qrCode: String, credential: SmartLaundryCredential) async throws -> SmartLaundryWasher {
        let raw = try Self.washerQRCode(from: [qrCode])
        let scan = try await request("devices/scanWasherCode", credential: credential, body: ["qrCode": raw])
        let op = WUSTOperation.laundryDiscovery
        let result = try op.required(scan, "data.result", as: Object.self)
        guard let id = orderField(result["deviceId"]) else {
            throw op.badField(result["deviceId"], "data.result.deviceId", expected: String.self)
        }
        let response = try await request("app/washer/devices/program/info", query: ["deviceId": id], credential: credential)
        let data = try op.required(response, "data", as: Object.self)
        func field(_ key: StaticString) throws -> String {
            let value = data[key.description]
            guard let text = orderField(value) else { throw op.badField(value, key, expected: String.self) }
            return text
        }
        guard try field("deviceId") == id else { throw op.issue(.inconsistent, "data.deviceId") }
        let no = try field("deviceNo"), storeID = try field("storeId"), name = try field("storeName")
        guard let type = integer(data["deviceTypeId"]) else {
            throw op.badField(data["deviceTypeId"], "data.deviceTypeId", expected: String.self)
        }
        let modes = try op.required(response, "data.deviceWashModel", as: [Object].self)
        guard [1, 2, 8, 9, 11, 12].contains(type) else { throw SmartLaundryCheckoutError.unsupported }
        for key: StaticString in ["isForceDetergent", "isForceDisinfectant"] {
            guard let raw = data[key.description] else { continue }
            guard let required = boolean(raw) else { throw op.badField(raw, key, expected: String.self) }
            if required { throw SmartLaundryCheckoutError.unsupported }
        }
        let programs = try parsePrograms(modes)
        if let raw = result["orderId"], !(raw is NSNull), orderField(raw) == nil {
            throw WUSTOperation.laundryDiscovery.badField(raw, "orderId", expected: String.self)
        }
        let existing = orderField(result["orderId"]).flatMap { $0 == "0" ? nil : $0 }
        if let raw = result["reason"], !(raw is NSNull), !(raw is String) {
            throw WUSTOperation.laundryDiscovery.issue(.type, "reason")
        }
        let reason = result["reason"] as? String
        if let raw = result["createOrderEnabled"], !(raw is NSNull), boolean(raw) == nil {
            throw WUSTOperation.laundryDiscovery.badField(raw, "createOrderEnabled", expected: String.self)
        }
        let enabled = boolean(result["createOrderEnabled"]) == true
        let state = WUSTDeviceAvailability.washer(reason: reason, hasOrder: existing != nil, enabled: enabled)
        return SmartLaundryWasher(deviceID: id, deviceNo: no, storeID: storeID, storeName: name, deviceTypeID: type,
                           programs: programs, canOrder: state == .idle,
                           reason: reason, existingOrderID: existing,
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
            return try await DeviceMutations.shared.perform(.device(washer.deviceID), for: credential) {
                try await createWasherOrderCore(washer: washer, program: program, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    func createWasherOrderCore(washer: SmartLaundryWasher, program: SmartLaundryProgram,
                                  credential: SmartLaundryCredential) async throws -> String {
        guard washer.canOrder, washer.availability == .idle, washer.programs.contains(program) else { throw SmartLaundryError.invalidInput }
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
    /// 按原订单号查询账单，并核对关联设备。
    public func fetchBill(orderID: String, washer: SmartLaundryWasher, credential: SmartLaundryCredential) async throws -> SmartLaundryBill {
        do { return try await fetchBillCore(orderID: orderID, washer: washer, credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func fetchBillCore(orderID: String, washer: SmartLaundryWasher, credential: SmartLaundryCredential) async throws -> SmartLaundryBill {
        let data = try await orderDetail(id: orderID, credential: credential, includePrice: true)
        let op = WUSTOperation.laundryOrder
        guard let deviceID = orderField(data["deviceId"]) else {
            throw op.badField(data["deviceId"], "data.deviceId", expected: String.self)
        }
        guard deviceID == washer.deviceID else { throw op.issue(.inconsistent, "data.deviceId") }
        guard let fen = amountFen(data["payPrice"]) else {
            throw op.badField(data["payPrice"], "data.payPrice", expected: String.self)
        }
        let (paid, pending) = try paymentState(data)
        let programID: Int?
        if let raw = data["deviceWashModelId"], !(raw is NSNull) {
            guard let number = integer(raw) else {
                throw op.badField(raw, "data.deviceWashModelId", expected: String.self)
            }
            programID = number
        } else { programID = nil }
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
        return SmartLaundryBill(orderID: orderID, amountFen: fen, paid: paid,
                         programID: programID, pending: pending,
                         paymentMethodFailure: methodFailure, channel: selectedChannel,
                         statusRemark: orderField(data["statusRemark"]), orderNumber: orderField(data["orderNo"]),
                         deviceID: washer.deviceID, branch: branch)
    }
    private func paymentState(_ data: Object) throws -> (paid: Bool, pending: Bool) {
        let op = WUSTOperation.laundryOrder
        guard let status = integer(data["status"]) else {
            throw op.badField(data["status"], "data.status", expected: String.self)
        }
        guard let flag = integer(data["payFlag"]) else {
            throw op.badField(data["payFlag"], "data.payFlag", expected: String.self)
        }
        guard flag == 0 || flag == 1 else { throw op.issue(.inconsistent, "data.payFlag") }
        return (flag == 1, (status == 10 || status == 17) && flag == 0)
    }
    /// 复核并取消待支付订单。与同一订单上的付款和启动操作互斥。
    public func cancelWasherOrder(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws {
        do {
            return try await DeviceMutations.shared.perform(.order(bill.orderID), for: credential) {
                try await cancelWasherOrderCore(bill: bill, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    func cancelWasherOrderCore(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws {
        guard bill.pending else { throw SmartLaundryError.invalidInput }
        let id = bill.orderID
        do {
            let detail = try await orderDetail(id: id, credential: credential)
            guard try paymentState(detail).pending, orderField(detail["deviceId"]) == bill.deviceID else {
                throw SmartLaundryCheckoutError.mismatch
            }
        } catch { throw WUSTOperation.laundryChange.submissionFailure(error, evidence: .notSubmitted) }
        try Task.checkCancellation()
        _ = try await request("orders/\(id)/cancel", credential: credential, body: ["orderId": id])
        // The cancellation was acknowledged. Failure of the independent verification
        // request cannot establish that the cancellation itself was rejected.
        let result: Object
        do { result = try await orderDetail(id: id, credential: credential) }
        catch { throw WUSTOperation.laundryChange.submissionFailure(error, evidence: .unknown) }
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
            return try await DeviceMutations.shared.perform(.order(bill.orderID), for: credential) {
                try await prepareWalletPaymentCore(bill: bill, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    func prepareWalletPaymentCore(bill: SmartLaundryBill, credential: SmartLaundryCredential) async throws -> SmartLaundryWalletAction {
        if let failure = bill.paymentMethodFailure {
            throw WUSTOperation.laundryChange.submissionFailure(failure, evidence: .notSubmitted)
        }
        guard let channel = bill.channel else { throw SmartLaundryCheckoutError.unavailable }
        // A bill may have stayed open while another device completed or cancelled it.
        do {
            let current = try await orderDetail(id: bill.orderID, credential: credential, includePrice: true)
            guard orderField(current["deviceId"]) == bill.deviceID,
                  orderField(current["orderNo"]) == bill.orderNumber,
                  integer(current["deviceWashModelId"]) == bill.programID,
                  amountFen(current["payPrice"]) == bill.amountFen else { throw SmartLaundryCheckoutError.mismatch }
            guard try paymentState(current).pending else { return .checkStatus }
        } catch { throw WUSTOperation.laundryChange.submissionFailure(error, evidence: .notSubmitted) }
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
    /// 查询服务端是否已确认原订单付款，不会发起新付款。
    public func isPaymentConfirmed(orderID: String, credential: SmartLaundryCredential) async throws -> Bool {
        do { return try await isPaymentConfirmedCore(orderID: orderID, credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func isPaymentConfirmedCore(orderID: String, credential: SmartLaundryCredential) async throws -> Bool {
        guard !orderID.isEmpty, orderID.utf8.allSatisfy({ (48...57).contains($0) }) else { throw SmartLaundryError.invalidInput }
        let result = try await request("app/payment/\(orderID)/lastPayStatus", credential: credential)
        let data = try WUSTOperation.laundryOrder.required(result, "data", as: Object.self)
        guard let status = integer(data["status"]) else {
            throw WUSTOperation.laundryOrder.badField(data["status"], "data.status", expected: String.self)
        }
        return status == 3
    }
}
