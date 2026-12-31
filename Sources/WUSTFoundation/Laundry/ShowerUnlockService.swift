import Foundation
/// 设备解锁请求返回的消息标识。
public struct ShowerUnlockReceipt: Decodable, Sendable {
    let messageID: String
    private enum CodingKeys: String, CodingKey { case messageID = "msgId" }
    /// 从解锁操作的响应中提取服务端消息编号。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try container.laundryID(forKey: .messageID)
        guard !messageID.isEmpty else { throw LaundryQueryError.responseFailure(.missingMessageID) }
    }
}
/// 控制淋浴和饮水设备并查询使用状态。
public struct ShowerUnlockService: Sendable {
    private let api: LaundryAPI
    /// 创建用于操作淋浴和饮水设备的服务。
    public init() { api = LaundryAPI(profile: .showerH5) }
    init(session: URLSession) { api = LaundryAPI(profile: .showerH5, session: session) }
    /// 按设备规格标识请求淋浴解锁，响应不明确时应先查询状态。
    public func unlock(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        do {
            return try await DeviceMutations.shared.perform(.sku(skuID), for: credential) {
                try await unlockCore(skuID: skuID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func unlockCore(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        try await unlock(skuID: skuID, path: "goods/shower/unlock", credential: credential)
    }
    /// 按设备规格标识请求饮水设备解锁，避免重复发送指令。
    public func unlockDrinkingWater(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        do {
            return try await DeviceMutations.shared.perform(.sku(skuID), for: credential) {
                try await unlockDrinkingWaterCore(skuID: skuID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func unlockDrinkingWaterCore(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        try await unlock(skuID: skuID, path: "goods/water/unlock", credential: credential)
    }
    /// 按商品标识结束当前饮水操作，后续通过用量接口核对。
    public func endDrinkingWater(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        do {
            return try await DeviceMutations.shared.perform(.device(goodsID), for: credential) {
                try await endDrinkingWaterCore(goodsID: goodsID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func endDrinkingWaterCore(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        try await endWater(goodsID: goodsID, path: "goods/endWater", credential: credential)
    }
    /// 按商品标识结束本次淋浴，结算状态需另行查询。
    public func endShower(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        do {
            return try await DeviceMutations.shared.perform(.device(goodsID), for: credential) {
                try await endShowerCore(goodsID: goodsID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func endShowerCore(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        try await endWater(goodsID: goodsID, path: "shower/goods/remoteEnd", credential: credential)
    }
    private func endWater(goodsID: String, path: String, credential: LaundryCredential) async throws -> Bool {
        guard !goodsID.isEmpty, goodsID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LaundryQueryError.invalidQuery
        }
        return try await post(path, fields: ["goodsId": goodsID], credential: credential)
    }
    /// 使用饮水设备的规格标识查询当前使用情况。
    public func drinkingWaterUsage(skuID: String, credential: LaundryCredential) async throws -> DrinkingWaterUsage {
        do { return try await drinkingWaterUsageCore(skuID: skuID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func drinkingWaterUsageCore(skuID: String, credential: LaundryCredential) async throws -> DrinkingWaterUsage {
        try await waterUsage(skuID: skuID, credential: credential)
    }
    /// 按设备规格标识读取使用状态和结算信息。
    public func waterUsage(skuID: String, credential: LaundryCredential) async throws -> DrinkingWaterUsage {
        do { return try await waterUsageCore(skuID: skuID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func waterUsageCore(skuID: String, credential: LaundryCredential) async throws -> DrinkingWaterUsage {
        try await post("goods/shower/sync", fields: ["skuId": skuID], credential: credential)
    }
    private func unlock(skuID: String, path: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        guard !skuID.isEmpty, skuID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LaundryQueryError.invalidQuery
        }
        return try await post(path, fields: ["skuId": skuID, "forbiddenPromotionTypes": ""], credential: credential)
    }
    /// 使用同一消息回执等待结果，不重新发送解锁命令。
    public func waitForUnlock(_ receipt: ShowerUnlockReceipt, credential: LaundryCredential) async throws -> Bool {
        do { return try await waitForUnlockCore(receipt, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func waitForUnlockCore(_ receipt: ShowerUnlockReceipt, credential: LaundryCredential) async throws -> Bool {
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            do {
                let result: DeviceMessage = try await post("machine/msg/sync", fields: ["msgId": receipt.messageID], credential: credential)
                if result.state == "OK" { return true }
            } catch LaundryQueryError.responseFailure(.missingData) {
                continue
            }
        }
        return false
    }
    private struct DeviceMessage: Decodable {
        let state: String?
    }
    private func post<T: Decodable>(_ path: String, fields: [String: String], credential: LaundryCredential) async throws -> T {
        try Task.checkCancellation()
        guard !credential.token.isEmpty else { throw LaundryAuthError.loginRequired }
        var form = fields
        form["token"] = credential.token
        do {
            guard let result: T = try await api.post(path, fields: form) else {
                throw LaundryQueryError.responseFailure(.missingData)
            }
            return result
        } catch LaundryQueryError.rejected(2) {
            throw LaundryAuthError.loginRequired
        }
    }
}
/// 饮水设备返回的使用状态和结算标识。
public struct DrinkingWaterUsage: Decodable, Sendable {
    /// 服务返回的状态码。
    public let statusCode: Int
    /// 本次操作是否已经结束。
    public let isEnded: Bool
    /// 该记录当前是否生效。
    public let isActive: Bool
    /// 服务生成的结算单号。
    public let settlementNumber: String?
    private enum CodingKeys: String, CodingKey { case status, amount, identify }
    /// 读取使用状态和结算编号，供中断恢复后核对。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.laundryInteger(forKey: .status)
        statusCode = status
        isEnded = status == 3 || status == 5
        isActive = status == 1 || status == 2 || status == 4
        let amount = try container.optionalAmount(forKey: .amount)
        let identify = try container.decodeIfPresent(String.self, forKey: .identify)
        if isEnded, let amount, amount > 0, let identify, !identify.isEmpty {
            settlementNumber = identify
        } else {
            settlementNumber = nil
        }
    }
}
