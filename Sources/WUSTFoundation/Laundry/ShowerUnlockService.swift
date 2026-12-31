import Foundation
public struct ShowerUnlockReceipt: Decodable, Sendable {
    let messageID: String
    private enum CodingKeys: String, CodingKey { case messageID = "msgId" }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try? container.decode(String.self, forKey: .messageID) {
            messageID = id
        } else {
            messageID = String(try container.decode(Int64.self, forKey: .messageID))
        }
        guard !messageID.isEmpty else { throw LaundryQueryError.responseFailure(.missingMessageID) }
    }
}
public struct ShowerUnlockService: Sendable {
    private let api: LaundryAPI
    public init() { api = LaundryAPI(profile: .showerH5) }
    init(session: URLSession) { api = LaundryAPI(profile: .showerH5, session: session) }
    public func unlock(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        do {
            return try await LaundryMutations.shared.perform(.sku(skuID), for: credential) {
                try await unlockCore(skuID: skuID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func unlockCore(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        try await unlock(skuID: skuID, path: "goods/shower/unlock", credential: credential)
    }
    public func unlockDrinkingWater(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        do {
            return try await LaundryMutations.shared.perform(.sku(skuID), for: credential) {
                try await unlockDrinkingWaterCore(skuID: skuID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func unlockDrinkingWaterCore(skuID: String, credential: LaundryCredential) async throws -> ShowerUnlockReceipt {
        try await unlock(skuID: skuID, path: "goods/water/unlock", credential: credential)
    }
    public func endDrinkingWater(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        do {
            return try await LaundryMutations.shared.perform(.device(goodsID), for: credential) {
                try await endDrinkingWaterCore(goodsID: goodsID, credential: credential)
            }
        }
        catch { throw WUSTOperation.deviceChange.outward(error) }
    }

    func endDrinkingWaterCore(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        try await endWater(goodsID: goodsID, path: "goods/endWater", credential: credential)
    }
    public func endShower(goodsID: String, credential: LaundryCredential) async throws -> Bool {
        do {
            return try await LaundryMutations.shared.perform(.device(goodsID), for: credential) {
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
    public func drinkingWaterUsage(skuID: String, credential: LaundryCredential) async throws -> DrinkingWaterUsage {
        do { return try await drinkingWaterUsageCore(skuID: skuID, credential: credential) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func drinkingWaterUsageCore(skuID: String, credential: LaundryCredential) async throws -> DrinkingWaterUsage {
        try await waterUsage(skuID: skuID, credential: credential)
    }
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
public struct DrinkingWaterUsage: Decodable, Sendable {
    public let statusCode: Int
    public let isEnded: Bool
    public let isActive: Bool
    public let settlementNumber: String?
    private enum CodingKeys: String, CodingKey { case status, amount, identify }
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
