import Foundation
import OSLog

public enum UJingError: Error, LocalizedError, Equatable {
    case invalidInput, loginRequired, verificationRequired, invalidResponse
    case http(Int), rejected(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidInput: "U 净查询或登录参数无效。"
        case .loginRequired: "请重新登录 U 净。"
        case .verificationRequired: "请先在 U 净 App 中完成验证。"
        case .invalidResponse: "无法识别 U 净返回的数据。"
        case .http(let status): "U 净请求失败（HTTP \(status)）。"
        case .rejected(let code): "U 净拒绝了请求（业务码 \(code)）。"
        }
    }
}

public struct UJingStore: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let distanceMeters: Double?
    public let idleWashers: Int
    public let totalWashers: Int
    /// Valid storeInfo rows in server order, including other equipment at this store.
    public let storeInfo: [UJingStoreInfo]
}

/// A category or group reported by stores/near. Multiple rows may share a category.
public struct UJingStoreInfo: Sendable, Equatable {
    /// This category is not a deviceTypeId.
    public let category: Int
    public let name: String?
    public let idle: Int
    public let total: Int
    /// Raw waitTime if supplied. The nearby endpoint's time unit is unconfirmed.
    public let waitTime: Int?
    public var isWasher: Bool { category == 1 }
}

public struct UJingStorePage: Sendable, Equatable {
    public enum Continuation: Sendable, Equatable {
        /// A later page contained a previously unseen washer store.
        case available(page: Int)
        case end
        /// No new store within the bounded lookahead, or a repeated server page.
        case unknown
        /// Only the speculative request failed. The current stores are still usable.
        case failed(UJingError)
        case networkFailure(URLError.Code)
    }

    public let page: Int
    public let rawCount: Int
    public let stores: [UJingStore]
    public let continuation: Continuation

    public var nextPage: Int? {
        if case .available(let page) = continuation { return page }
        return nil
    }
}

/// A device type at a store, not an individual machine.
public struct UJingMachineGroup: Sendable, Equatable {
    public let name: String
    public let idle: Int
    public let total: Int
    public let waitMinutes: Int?
}

/// Encoded data contains a bearer token. Encrypt before storing or syncing.
public struct UJingCredential: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let token: String
    fileprivate let mobileID: UUID?
    private enum CodingKeys: String, CodingKey { case token, mobileID }

    public var debugDescription: String { description }
    public var description: String { "UJingCredential(<redacted>)" }

    public init(token: String) throws {
        try self.init(token: token, mobileID: nil)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(token: values.decode(String.self, forKey: .token),
                      mobileID: values.decodeIfPresent(UUID.self, forKey: .mobileID))
    }

    fileprivate init(token: String, mobileID: UUID?) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw UJingError.invalidInput
        }
        self.token = token
        self.mobileID = mobileID
    }
}

public struct UJingDiscovery: Sendable {
    private let session: URLSession
    private let mobileID = UUID()

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    public func sendSMSCode(to mobile: String) async throws {
        guard Self.validPhone(mobile) else { throw UJingError.invalidInput }
        _ = try await request("captcha", query: ["mobile": mobile, "type": "1"])
    }

    public func login(mobile: String, code: String) async throws -> UJingCredential {
        guard Self.validPhone(mobile), (4...8).contains(code.count),
              code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw UJingError.invalidInput }
        let data = try await request("login", body: ["mobile": mobile, "captcha": code])
        guard let result = data["data"] as? Object else { throw UJingError.invalidResponse }
        if let flag = result["isTempToken"], (flag as? Bool) != false && integer(flag) != 0 {
            throw UJingError.verificationRequired
        }
        guard let token = result["token"] as? String else { throw UJingError.invalidResponse }
        return try UJingCredential(token: token, mobileID: mobileID)
    }

    private static func validPhone(_ value: String) -> Bool {
        value.count == 11 && value.first == "1" && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Defaults to the Huangjiahu campus. Page numbers start at 1.
    public func fetchNearbyStores(
        credential: UJingCredential, latitude: Double = 30.439405, longitude: Double = 114.268024,
        radiusMeters: Int = 2000, page: Int = 1, keyword: String = ""
    ) async throws -> [UJingStore] {
        try await nearbyPage(credential: credential, latitude: latitude, longitude: longitude,
                             radiusMeters: radiusMeters, page: page, keyword: keyword).stores
    }

    /// Checks up to three following pages. Pass only IDs from earlier pages of this same search.
    public func fetchNearbyStorePage(
        credential: UJingCredential, latitude: Double = 30.439405, longitude: Double = 114.268024,
        radiusMeters: Int = 2000, page: Int = 1, keyword: String = "", excludingStoreIDs: Set<String> = []
    ) async throws -> UJingStorePage {
        func load(_ number: Int) async throws -> RawPage {
            try Task.checkCancellation()
            return try await nearbyPage(credential: credential, latitude: latitude, longitude: longitude,
                                        radiusMeters: radiusMeters, page: number, keyword: keyword)
        }
        let current = try await load(page)
        let stores = current.stores.filter { !excludingStoreIDs.contains($0.id) }
        func result(_ continuation: UJingStorePage.Continuation) -> UJingStorePage {
            UJingStorePage(page: page, rawCount: current.count, stores: stores, continuation: continuation)
        }
        guard current.count > 0 else { return result(.end) }
        let seen = excludingStoreIDs.union(stores.map(\.id))
        var fingerprints = [current.ids]
        var candidate = page
        do {
            for _ in 1...3 {
                guard candidate < Int.max else { return result(.unknown) }
                candidate += 1
                let next = try await load(candidate)
                if next.count == 0 { return result(.end) }
                if next.stores.contains(where: { !seen.contains($0.id) }) {
                    return result(.available(page: candidate))
                }
                if !next.ids.isEmpty, fingerprints.contains(next.ids) { return result(.unknown) }
                fingerprints.append(next.ids)
            }
        } catch let error as UJingError {
            try Task.checkCancellation()
            return result(.failed(error))
        } catch let error as URLError where error.code != .cancelled {
            try Task.checkCancellation()
            return result(.networkFailure(error.code))
        }
        return result(.unknown)
    }

    private struct RawPage {
        let count: Int
        let ids: Set<String>
        let stores: [UJingStore]
    }

    private func storeID(_ store: Object) -> String? {
        (store["id"] as? String) ?? (store["id"] as? Int).map(String.init)
    }

    private func nearbyPage(credential: UJingCredential, latitude: Double, longitude: Double,
                            radiusMeters: Int, page: Int, keyword: String) async throws -> RawPage {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude),
              radiusMeters > 0, page > 0 else { throw UJingError.invalidInput }
        // The server spells longitude "lont".
        var query = ["lat": String(latitude), "lont": String(longitude), "scope": String(radiusMeters),
                     "page": String(page), "size": "50", "mode": "BA"]
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { query["keyword"] = term }
        let response = try await request("stores/near", query: query, credential: credential)
        guard let data = response["data"] as? Object, let stores = data["storeList"] as? [Object] else {
            throw UJingError.invalidResponse
        }
        var seen = Set<String>()
        let visible: [UJingStore] = try stores.compactMap { store in
            if store["storeInfo"] == nil || store["storeInfo"] is NSNull { return nil }
            guard let items = store["storeInfo"] as? [Object] else { throw UJingError.invalidResponse }
            let rows: [UJingStoreInfo] = try items.compactMap { item in
                guard let category = integer(item["category"]) else { throw UJingError.invalidResponse }
                guard let values = try? counts(item["access"], item["num"]) else {
                    // Never undercount washers. Other equipment did not affect the original summary.
                    if category == 1 { throw UJingError.invalidResponse }
                    return nil
                }
                let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return UJingStoreInfo(category: category, name: name?.isEmpty == true ? nil : name,
                                      idle: values.idle, total: values.total,
                                      waitTime: integer(item["waitTime"]).flatMap { $0 >= 0 ? $0 : nil })
            }
            var idle = 0, total = 0
            for row in rows where row.isWasher {
                guard total <= Int.max - row.total else { throw UJingError.invalidResponse }
                idle += row.idle
                total += row.total
            }
            guard total > 0 else { return nil }
            let id = storeID(store)
            guard let id, !id.isEmpty, let name = store["name"] as? String, !name.isEmpty else {
                throw UJingError.invalidResponse
            }
            guard seen.insert(id).inserted else { return nil }
            let distance = number(store["distance"]).flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
            return UJingStore(id: id, name: name, distanceMeters: distance, idleWashers: idle,
                              totalWashers: total, storeInfo: rows)
        }
        return RawPage(count: stores.count, ids: Set(stores.compactMap(storeID)), stores: visible)
    }

    /// Includes other equipment such as dryers when returned by the store.
    public func fetchMachineGroups(storeID: String, credential: UJingCredential) async throws -> [UJingMachineGroup] {
        guard !storeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw UJingError.invalidInput }
        let query = ["storeId": storeID]
        let response = try await request("devices/reserve", query: query, credential: credential)
        do {
            return try reserveGroups(response)
        } catch UJingError.invalidResponse {
            // Use one consistent snapshot. A missing count is not evidence of zero availability.
            try Task.checkCancellation()
            return try await fetchStoreMachineGroups(storeID: storeID, credential: credential)
        }
    }

    /// Read store statistics directly, without requesting reservation availability or wait times.
    public func fetchStoreMachineGroups(storeID: String, credential: UJingCredential) async throws -> [UJingMachineGroup] {
        guard !storeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw UJingError.invalidInput }
        let query = ["storeId": storeID]
        let info = try await request("app/washer/store/info", query: query, credential: credential)
        guard let data = info["data"] as? Object, let tags = data["deviceTags"] as? [Object],
              !tags.isEmpty else {
            throw ParsingDiagnostics.failure(UJingError.invalidResponse, "store/info data.deviceTags missing or empty")
        }
        return try tags.map { tag in
            guard let values = try? counts(tag["idleNum"], tag["totalNum"]) else {
                throw ParsingDiagnostics.failure(UJingError.invalidResponse, "store/info invalid idleNum/totalNum")
            }
            return UJingMachineGroup(name: tag["deviceTypeName"] as? String ?? "未命名机型",
                                     idle: values.idle, total: values.total, waitMinutes: nil)
        }
    }

    private func reserveGroups(_ response: Object) throws -> [UJingMachineGroup] {
        guard let data = response["data"] as? Object, let groups = data["devices"] as? [Object] else {
            throw ParsingDiagnostics.failure(UJingError.invalidResponse, "reserve invalid data.devices")
        }
        return try groups.map { group in
            guard let device = group["device"] as? Object else {
                throw ParsingDiagnostics.failure(UJingError.invalidResponse, "reserve invalid devices[].device")
            }
            guard let values = try? counts(device["free"], device["total"]) else {
                throw ParsingDiagnostics.failure(UJingError.invalidResponse, "reserve invalid free/total")
            }
            return UJingMachineGroup(name: device["deviceTypeName"] as? String ?? "未命名机型",
                                     idle: values.idle, total: values.total,
                                     waitMinutes: integer(device["waitTime"]).flatMap { $0 > 0 ? $0 : nil })
        }
    }

    typealias Object = [String: Any]

    private func number(_ value: Any?) -> Double? {
        if let text = value as? String { return Double(text) }
        guard let numeric = value as? NSNumber, CFGetTypeID(numeric) != CFBooleanGetTypeID() else { return nil }
        return numeric.doubleValue
    }

    func integer(_ value: Any?) -> Int? {
        number(value).flatMap(Int.init(exactly:))
    }

    private func counts(_ available: Any?, _ capacity: Any?) throws -> (idle: Int, total: Int) {
        guard let idle = integer(available), let total = integer(capacity), idle >= 0, idle <= total else {
            throw UJingError.invalidResponse
        }
        return (idle, total)
    }

    func request(_ path: String, query: [String: String] = [:], credential: UJingCredential? = nil,
                         body: Object? = nil) async throws -> Object {
        let endpoint = path.hasSuffix("/detail") ? "orders/{id}/detail" : (path.hasSuffix("/lastPayStatus") ? "app/payment/{id}/lastPayStatus" : path)
        var parts = URLComponents(string: "https://phoenix.ujing.online/api/v1/" + path)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw UJingError.invalidInput }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.allHTTPHeaderFields = [
            "x-app-code": credential == nil ? "ZI" : "ZA", "x-app-version": "2.4.18",
            "x-mobile-id": (credential?.mobileID ?? mobileID).uuidString, "x-mobile-brand": "apple", "Accept": "application/json",
            "User-Agent": "U jing/2.4.18 (iPhone; iOS 17.3; Scale/3.00)"
        ]
        if let credential { request.setValue("Bearer " + credential.token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (bytes, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw UJingError.invalidResponse }
        if http.statusCode == 401 { throw UJingError.loginRequired }
        guard (200..<300).contains(http.statusCode) else { throw UJingError.http(http.statusCode) }
        let json = try? JSONSerialization.jsonObject(with: bytes)
        // Some BLE endpoints return an unwrapped object or an array of packages.
        if path.hasPrefix("ble/") {
            if let array = json as? [Object], path == "ble/command/acquire" { return ["data": array] }
            if let object = json as? Object, object["code"] == nil, object["data"] == nil,
               object["command"] != nil || object["errorCode"] != nil || object["deviceStatus"] != nil {
                return ["data": object]
            }
        }
        guard let result = json as? Object,
              let code = integer(result["code"]) else {
            throw ParsingDiagnostics.failure(UJingError.invalidResponse, "\(endpoint) invalid envelope or code")
        }
        if code == 401 { throw UJingError.loginRequired }
        guard code == 0 || code == 200 else {
            // Log only the endpoint template. Never include query items, response text or headers.
            Logger(subsystem: "WUSTFoundation", category: "UJing")
                .error("Rejected endpoint=\(endpoint, privacy: .public) code=\(code, privacy: .public)")
            throw UJingError.rejected(code)
        }
        return result
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

/// A signed-in user's order snapshot. Status describes the order, not the store's inventory.
public struct UJingOrder: Identifiable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let id: String
    public let storeName: String?
    public let deviceID: String?
    public let deviceNo: String?
    public let deviceTypeName: String?
    public let status: Int?
    public let statusRemark: String?
    public let createdAt: Date?
    public let isPaused: Bool?
    public let remainingSeconds: Int?
    public let observedAt: Date

    /// Estimate for an active self-clean or wash cycle only.
    public var estimatedEndTime: Date? {
        guard status == 30 || status == 40, isPaused != true,
              let remainingSeconds, remainingSeconds > 0 else { return nil }
        return observedAt.addingTimeInterval(TimeInterval(remainingSeconds))
    }

    public var description: String { "UJingOrder(<redacted>)" }
    public var debugDescription: String { description }
}

extension UJingDiscovery {
    /// Requests the current account's running list, then refreshes each order from its detail endpoint.
    public func fetchRunningOrders(credential: UJingCredential) async throws -> [UJingOrder] {
        let response = try await request("orders/running", credential: credential)
        guard let rows = response["data"] as? [Object] else { throw UJingError.invalidResponse }
        var orders: [UJingOrder] = []
        var seen = Set<String>()
        for row in rows {
            try Task.checkCancellation()
            guard let id = orderField(row["orderId"]) else { throw UJingError.invalidResponse }
            guard seen.insert(id).inserted else { continue }
            let detail = try await orderDetail(id: id, credential: credential)
            orders.append(try orderSnapshot(detail, summary: row))
        }
        return orders
    }

    /// One server page, starting at 1. The server may repeat records across pages.
    public func fetchHistoryOrders(credential: UJingCredential, page: Int = 1, size: Int = 10) async throws -> [UJingOrder] {
        guard page > 0, size > 0 else { throw UJingError.invalidInput }
        let response = try await request("orders/history", query: ["page": String(page), "size": String(size)],
                                         credential: credential)
        guard let rows = response["data"] as? [Object] else { throw UJingError.invalidResponse }
        return try rows.map { try orderSnapshot($0) }
    }

    /// Refresh a previously returned order without fetching the whole list.
    public func fetchOrderDetail(orderID: String, credential: UJingCredential) async throws -> UJingOrder {
        let detail = try await orderDetail(id: orderID, credential: credential)
        return try orderSnapshot(detail)
    }

    func orderDetail(id: String, credential: UJingCredential, includePrice: Bool = false) async throws -> Object {
        guard !id.isEmpty, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw UJingError.invalidInput }
        let response = try await request("orders/\(id)/detail", query: includePrice ? ["additional": "price"] : [:], credential: credential)
        guard let detail = response["data"] as? Object, orderField(detail["orderId"]) == id else {
            throw UJingError.invalidResponse
        }
        return detail
    }

    func orderField(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let id = UInt64(number.stringValue) else { return nil }
        return String(id)
    }

    private func orderSnapshot(_ row: Object, summary: Object = [:]) throws -> UJingOrder {
        guard let id = orderField(row["orderId"]) else { throw UJingError.invalidResponse }
        func field(_ key: String) -> String? { orderField(row[key]) ?? orderField(summary[key]) }
        let created = field("createAt").flatMap { text in
            (try? Date(text, strategy: .iso8601)) ??
                (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
        }
        var paused: Bool?
        if let flag = row["isPauseStatus"] ?? summary["isPauseStatus"], !(flag is NSNull) {
            if let value = flag as? Bool { paused = value }
            else if let value = integer(flag) { paused = value != 0 }
            else if let text = flag as? String, let value = Bool(text.lowercased()) { paused = value }
            else { throw UJingError.invalidResponse }
        }
        return UJingOrder(id: id, storeName: field("storeName"), deviceID: field("deviceId"),
                          deviceNo: field("deviceNo"), deviceTypeName: field("deviceTypeName"),
                          status: integer(row["status"]), statusRemark: orderField(row["statusRemark"]),
                          createdAt: created, isPaused: paused,
                          remainingSeconds: integer(row["remainTime"]).flatMap { $0 >= 0 ? $0 : nil },
                          observedAt: Date())
    }
}
