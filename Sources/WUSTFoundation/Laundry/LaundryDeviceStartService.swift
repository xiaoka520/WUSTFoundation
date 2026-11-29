import Foundation

/// Scan-to-payment preparation for supported Qiekj IoT devices.
/// Payment SDK UI belongs to the host App; a prepayment response is not a running device.
public struct LaundryDeviceStartService: Sendable {
    private let api: LaundryAPI
    private let orders: LaundryOrderService

    public init() {
        api = LaundryAPI(profile: .signedApp)
        orders = LaundryOrderService()
    }
    public init(session: URLSession) {
        api = LaundryAPI(profile: .signedApp, session: session)
        orders = LaundryOrderService(session: session)
    }

    public func resolveQRCode(_ code: LaundryQRCode, credential: LaundryCredential) async throws -> LaundryScannedDevice {
        let result: LaundryScannedDevice = try await post("goods/scan/v2", fields: ["NQT": code.nqt], credential: credential)
        guard Self.isGoodsID(result.id) else { throw LaundryQueryError.invalidResponse }
        return result
    }

    public func fetchDetails(goodsID: String, credential: LaundryCredential) async throws -> LaundryDeviceDetails {
        guard Self.isGoodsID(goodsID) else { throw LaundryQueryError.invalidQuery }
        let result: LaundryDeviceDetails = try await post("goods/normal/details", fields: ["goodsId": goodsID], credential: credential)
        guard result.goodsID == goodsID, !result.name.isEmpty, Self.isGoodsID(result.organizationID),
              result.payTypes.allSatisfy({ $0 >= 0 }) else {
            throw LaundryQueryError.invalidResponse
        }
        return result
    }

    public func fetchModes(goodsID: String, credential: LaundryCredential) async throws -> [LaundryDeviceMode] {
        guard Self.isGoodsID(goodsID) else { throw LaundryQueryError.invalidQuery }
        let result: [LaundryDeviceMode] = try await post("goods/normal/skus", fields: ["goodsId": goodsID], credential: credential)
        guard Set(result.map(\.skuID)).count == result.count,
              result.allSatisfy({ Self.isGoodsID($0.skuID) && !$0.name.isEmpty && !$0.price.isEmpty }) else {
            throw LaundryQueryError.invalidResponse
        }
        return result
    }

    /// Read-only: resolves the scanned code and loads the device and its modes. Creates no order.
    public func fetchOptions(qrCode: LaundryQRCode, credential: LaundryCredential) async throws -> LaundryDeviceOptions {
        let scanned = try await resolveQRCode(qrCode, credential: credential)
        let device = try await fetchDetails(goodsID: scanned.id, credential: credential)
        let modes = try await fetchModes(goodsID: scanned.id, credential: credential)
        return LaundryDeviceOptions(scannedDevice: scanned, device: device, modes: modes)
    }

    /// Creates one order. Call only for the mode the user selected; does not retry automatically.
    public func createTrade(goodsID: String, modeID: String, promotions: [LaundryPromotion] = [],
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
        guard Self.isOrderID(result.orderID), !result.tradeNo.isEmpty else { throw LaundryQueryError.invalidResponse }
        return result
    }

    /// The API field is named orderNo, but upstream sends trade.create's orderId here.
    public func preparePayment(orderID: String, method: LaundryPaymentMethod,
                               credential: LaundryCredential) async throws -> LaundryPayment {
        guard Self.isOrderID(orderID), method.rawValue >= 0 else { throw LaundryQueryError.invalidQuery }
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

    /// Resume an existing order without silently switching its bound payment method.
    public func preparePayment(binding: LaundryPaymentBinding, credential: LaundryCredential) async throws -> LaundryPayment {
        try await preparePayment(orderID: binding.orderID, method: binding.method, credential: credential)
    }

    /// Use the only server-listed method, or validate an explicit selection when there are several.
    public func selectPaymentMethod(options: LaundryDeviceOptions,
                                    preferred: LaundryPaymentMethod? = nil) throws -> LaundryPaymentMethod {
        let available = Set(options.device.payTypes)
        if let preferred {
            guard available.contains(preferred.rawValue) else { throw LaundryDeviceStartError.unsupportedPaymentMethod }
            return preferred
        }
        guard !available.isEmpty else { throw LaundryDeviceStartError.unsupportedPaymentMethod }
        guard available.count == 1 else { throw LaundryDeviceStartError.paymentMethodRequired }
        guard let raw = available.first, let method = LaundryPaymentMethod(rawValue: raw) else {
            throw LaundryDeviceStartError.unsupportedPaymentMethod
        }
        return method
    }

    /// Creates the selected order and obtains its payment parameters. Does not pay by itself.
    public func prepareStart(options: LaundryDeviceOptions, modeID: String, paymentMethod: LaundryPaymentMethod? = nil,
                             promotions: [LaundryPromotion] = [], credential: LaundryCredential) async throws -> LaundryPreparedDeviceStart {
        guard options.device.goodsID == options.scannedDevice.id,
              options.modes.contains(where: { $0.skuID == modeID }),
              promotions.allSatisfy({ $0.organizationID == options.device.organizationID }) else {
            throw LaundryDeviceStartError.invalidSelection
        }
        let method = try selectPaymentMethod(options: options, preferred: paymentMethod)
        let trade = try await createTrade(goodsID: options.device.goodsID, modeID: modeID,
                                          promotions: promotions, credential: credential)
        let binding = LaundryPaymentBinding(orderID: trade.orderID, method: method)
        do {
            let payment = try await preparePayment(binding: binding, credential: credential)
            return LaundryPreparedDeviceStart(trade: trade, payment: payment, binding: binding)
        } catch {
            throw LaundryPaymentPreparationError(trade: trade, binding: binding, underlyingError: error)
        }
    }

    /// Recheck after the App's payment callback. Inspect the returned server order status.
    public func fetchStartStatus(orderID: String, credential: LaundryCredential) async throws -> LaundryOrderSnapshot {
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
            guard let result else { throw LaundryQueryError.invalidResponse }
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
