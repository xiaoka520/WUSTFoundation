import Foundation
/// 解析设备、查询程序和支付方式并处理设备订单。
public struct LaundryDeviceStartService: Sendable {
    private let api: LaundryAPI
    private let orders: LaundryOrderService
    /// 创建设备操作服务，后续请求需传入对应账号的凭证。
    public init() {
        api = LaundryAPI(profile: .signedApp)
        orders = LaundryOrderService()
    }
    /// 使用调用方提供的网络会话，后续请求沿用该会话的配置。
    public init(session: URLSession) {
        api = LaundryAPI(profile: .signedApp, session: session)
        orders = LaundryOrderService(session: session)
    }
    /// 用扫码结果解析设备和所属门店，不创建订单。
    public func resolveQRCode(_ code: LaundryQRCode, credential: LaundryCredential) async throws -> LaundryScannedDevice {
        do { return try await resolveQRCodeCore(code, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func resolveQRCodeCore(_ code: LaundryQRCode, credential: LaundryCredential) async throws -> LaundryScannedDevice {
        let result: LaundryScannedDevice = try await post("goods/scan/v2", fields: [code.kind.rawValue: code.value], credential: credential)
        guard Self.isGoodsID(result.id) else { throw LaundryQueryError.responseFailure(.invalidDeviceID) }
        return result
    }
    /// 使用商品标识查询设备、机构和支持的付款方式。
    public func fetchDetails(goodsID: String, credential: LaundryCredential) async throws -> LaundryDeviceDetails {
        do { return try await fetchDetailsCore(goodsID: goodsID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchDetailsCore(goodsID: String, credential: LaundryCredential) async throws -> LaundryDeviceDetails {
        guard Self.isGoodsID(goodsID) else { throw LaundryQueryError.invalidQuery }
        let result: LaundryDeviceDetails = try await post("goods/normal/details", fields: ["goodsId": goodsID], credential: credential)
        guard result.goodsID == goodsID, !result.name.isEmpty, Self.isGoodsID(result.organizationID),
              result.payTypes.allSatisfy({ $0 >= 0 }) else {
            throw LaundryQueryError.responseFailure(.invalidDevice)
        }
        return result
    }
    /// 查询设备当前可选的运行程序与价格。
    public func fetchModes(goodsID: String, credential: LaundryCredential) async throws -> [LaundryDeviceMode] {
        do { return try await fetchModesCore(goodsID: goodsID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchModesCore(goodsID: String, credential: LaundryCredential) async throws -> [LaundryDeviceMode] {
        guard Self.isGoodsID(goodsID) else { throw LaundryQueryError.invalidQuery }
        let result: [LaundryDeviceMode] = try await post("goods/normal/skus", fields: ["goodsId": goodsID], credential: credential)
        guard Set(result.map(\.skuID)).count == result.count,
              result.allSatisfy({ Self.isGoodsID($0.skuID) && !$0.name.isEmpty && !$0.price.isEmpty }) else {
            throw LaundryQueryError.responseFailure(.invalidModes)
        }
        return result
    }
    /// 将扫码记录、设备详情和运行程序组合成可供选择的选项。
    public func fetchOptions(qrCode: LaundryQRCode, credential: LaundryCredential) async throws -> LaundryDeviceOptions {
        do { return try await fetchOptionsCore(qrCode: qrCode, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchOptionsCore(qrCode: LaundryQRCode, credential: LaundryCredential) async throws -> LaundryDeviceOptions {
        let scanned = try await resolveQRCode(qrCode, credential: credential)
        let device = try await fetchDetails(goodsID: scanned.id, credential: credential)
        let modes = try await fetchModes(goodsID: scanned.id, credential: credential)
        return LaundryDeviceOptions(scannedDevice: scanned, device: device, modes: modes)
    }
    /// 提交一次下单请求。同一账号对同一设备的并发下单会被拒绝。
    public func createTrade(goodsID: String, modeID: String, promotions: [LaundryPromotion] = [],
                            credential: LaundryCredential) async throws -> LaundryTrade {
        do {
            return try await DeviceMutations.shared.perform(.device(goodsID), for: credential) {
                try await createTradeCore(goodsID: goodsID, modeID: modeID, promotions: promotions, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func createTradeCore(goodsID: String, modeID: String, promotions: [LaundryPromotion] = [],
                            credential: LaundryCredential) async throws -> LaundryTrade {
        guard Self.isGoodsID(goodsID), Self.isGoodsID(modeID), promotions.allSatisfy(Self.isValidPromotion) else {
            throw LaundryQueryError.invalidQuery
        }
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let items = [["amount": "1", "goodsId": goodsID, "num": "1", "skuId": modeID, "soldType": "1"]]
        let result: LaundryTrade = try await post("trade/create", fields: [
            "items": String(decoding: try encoder.encode(items), as: UTF8.self),
            "promotions": String(decoding: try encoder.encode(promotions), as: UTF8.self),
        ], credential: credential)
        guard Self.isOrderID(result.orderID), !result.tradeNo.isEmpty else { throw LaundryQueryError.responseFailure(.invalidTrade) }
        return result
    }
    /// 以已有订单准备支付，不会新建订单。返回参数仅供支付流程使用。
    public func preparePayment(orderID: String, method: LaundryPaymentMethod = LaundryPaymentMethod(rawValue: 1501)!,
                               credential: LaundryCredential) async throws -> LaundryPayment {
        do {
            return try await DeviceMutations.shared.perform(.order(orderID), for: credential) {
                try await preparePaymentCore(orderID: orderID, method: method, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func preparePaymentCore(orderID: String, method: LaundryPaymentMethod = LaundryPaymentMethod(rawValue: 1501)!,
                               credential: LaundryCredential) async throws -> LaundryPayment {
        guard Self.isOrderID(orderID) else { throw LaundryQueryError.invalidQuery }
        guard method.rawValue == 1501 else { throw LaundryDeviceStartError.unsupportedPaymentMethod }
        try Task.checkCancellation()
        let result: LaundryPayment = try await post("pay/unify/prePay", fields: [
            "orderNo": orderID, "payType": String(method.rawValue),
        ], credential: credential)
        guard !result.prepayParameters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !result.gateway.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LaundryDeviceStartError.invalidPaymentResponse
        }
        return result
    }
    /// 以已有订单准备支付，不会新建订单。返回参数仅供支付流程使用。
    public func preparePayment(binding: LaundryPaymentBinding, credential: LaundryCredential) async throws -> LaundryPayment {
        do { return try await preparePaymentCore(binding: binding, credential: credential) }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func preparePaymentCore(binding: LaundryPaymentBinding, credential: LaundryCredential) async throws -> LaundryPayment {
        try await preparePayment(orderID: binding.orderID, method: binding.method, credential: credential)
    }
    /// 检查设备支持的支付类型。指定未支持的付款方式时抛出错误。
    public func selectPaymentMethod(options: LaundryDeviceOptions,
                                    preferred: LaundryPaymentMethod? = nil) throws -> LaundryPaymentMethod {
        do { return try selectPaymentMethodCore(options: options, preferred: preferred) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func selectPaymentMethodCore(options: LaundryDeviceOptions,
                                    preferred: LaundryPaymentMethod? = nil) throws -> LaundryPaymentMethod {
        if let preferred, preferred.rawValue != 1501 {
            throw LaundryDeviceStartError.unsupportedPaymentMethod
        }
        return LaundryPaymentMethod(rawValue: 1501)!
    }
    /// 创建订单并准备预支付。若失败包含 pendingPayment，请保留绑定以便核对原单。
    public func prepareStart(options: LaundryDeviceOptions, modeID: String, paymentMethod: LaundryPaymentMethod? = nil,
                             promotions: [LaundryPromotion] = [], credential: LaundryCredential) async throws -> LaundryPreparedDeviceStart {
        do {
            return try await DeviceMutations.shared.perform(.device(options.device.goodsID), for: credential) {
                try await prepareStartCore(options: options, modeID: modeID, paymentMethod: paymentMethod, promotions: promotions, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func prepareStartCore(options: LaundryDeviceOptions, modeID: String, paymentMethod: LaundryPaymentMethod? = nil,
                             promotions: [LaundryPromotion] = [], credential: LaundryCredential) async throws -> LaundryPreparedDeviceStart {
        guard options.device.goodsID == options.scannedDevice.id,
              options.modes.filter({ $0.skuID == modeID }).count == 1,
              promotions.allSatisfy({ $0.organizationID == options.device.organizationID }) else {
            throw LaundryDeviceStartError.invalidSelection
        }
        let method = try selectPaymentMethodCore(options: options, preferred: paymentMethod)
        let trade = try await createTradeCore(goodsID: options.device.goodsID, modeID: modeID,
                                          promotions: promotions, credential: credential)
        let binding = LaundryPaymentBinding(orderID: trade.orderID, method: method)
        do {
            let payment = try await preparePaymentCore(binding: binding, credential: credential)
            return LaundryPreparedDeviceStart(trade: trade, payment: payment, binding: binding)
        } catch {
            throw LaundryPaymentPreparationError(trade: trade, binding: binding, underlyingError: error)
        }
    }
    /// 通过原订单查询启动状态。响应丢失时先查询，避免再次创建订单。
    public func fetchStartStatus(orderID: String, credential: LaundryCredential) async throws -> LaundryOrderSnapshot {
        do { return try await fetchStartStatusCore(orderID: orderID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func fetchStartStatusCore(orderID: String, credential: LaundryCredential) async throws -> LaundryOrderSnapshot {
        guard Self.isOrderID(orderID) else { throw LaundryQueryError.invalidQuery }
        return try await orders.fetchOrderDetail(orderID: orderID, credential: credential)
    }
    private func post<Payload: Decodable>(
        _ path: String, fields: [String: String], credential: LaundryCredential
    ) async throws -> Payload {
        guard !credential.token.isEmpty else { throw LaundryAuthError.loginRequired }
        var fields = fields
        fields["token"] = credential.token
        do {
            let result: Payload? = try await api.post(path, fields: fields)
            guard let result else { throw LaundryQueryError.responseFailure(.missingData) }
            return result
        } catch LaundryQueryError.rejected(2) {
            throw LaundryAuthError.loginRequired
        }
    }
    private static func isGoodsID(_ value: String) -> Bool {
        isNonnegativeID(value) && value.utf8.contains(where: { $0 != 48 })
    }
    private static func isNonnegativeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 32 && value.utf8.allSatisfy { (48...57).contains($0) }
    }
    private static func isOrderID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 256
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
    private static func isValidPromotion(_ value: LaundryPromotion) -> Bool {
        isGoodsID(value.organizationID) && isNonnegativeID(value.assetID) && isNonnegativeID(value.promotionID)
            && isNonnegativeID(value.promotionType) && (value.oldPromotionID.map(isNonnegativeID) ?? true)
    }
}
