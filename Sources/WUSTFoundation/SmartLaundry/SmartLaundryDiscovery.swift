import Foundation
import OSLog
public enum SmartLaundryError: Error, LocalizedError, Equatable {
    case invalidInput, loginRequired, verificationRequired
    case http(Int), rejected(Int)
    case response(WUSTFailure)
    public var errorDescription: String? {
        switch self {
        case .invalidInput: "自助洗衣查询或登录参数无效。"
        case .loginRequired: "请重新登录自助洗衣。"
        case .verificationRequired: "请先在自助洗衣 App 中完成验证。"
        case .response(let failure): failure.localizedDescription
        case .http(let status): "自助洗衣请求失败（HTTP \(status)）。"
        case .rejected(let code): "自助洗衣拒绝了请求（业务码 \(code)）。"
        }
    }
}
public struct SmartLaundryStore: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let distanceMeters: Double?
    public let idleWashers: Int
    public let totalWashers: Int
    public let storeInfo: [SmartLaundryStoreInfo]
}
public struct SmartLaundryStoreInfo: Sendable, Equatable {
    public let category: Int
    public let name: String?
    public let idle: Int
    public let total: Int
    public let waitTime: Int?
    public var isWasher: Bool { category == 1 }
}
public struct SmartLaundryStorePage: Sendable, Equatable {
    public enum Continuation: Sendable, Equatable {
        case available(page: Int)
        case end
        case unknown
        case failed(SmartLaundryError)
        case networkFailure(URLError.Code)
    }
    public let page: Int
    public let rawCount: Int
    public let stores: [SmartLaundryStore]
    public let continuation: Continuation
    public var nextPage: Int? {
        if case .available(let page) = continuation { return page }
        return nil
    }
}
public struct SmartLaundryMachineGroup: Sendable, Equatable {
    public let name: String
    public let idle: Int
    public let total: Int
    public let waitMinutes: Int?
}
public struct SmartLaundryCredential: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let token: String
    fileprivate let mobileID: UUID?
    private enum CodingKeys: String, CodingKey { case token, mobileID }
    public var debugDescription: String { description }
    public var description: String { "SmartLaundryCredential(<redacted>)" }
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
            throw SmartLaundryError.invalidInput
        }
        self.token = token
        self.mobileID = mobileID
    }
}
public struct SmartLaundryDiscovery: Sendable {
    private let session: URLSession
    private let mobileID = UUID()
    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }
    public func sendSMSCode(to mobile: String) async throws {
        do { return try await sendSMSCodeCore(to: mobile) }
        catch { throw WUSTOperation.laundryLogin.outward(error) }
    }

    func sendSMSCodeCore(to mobile: String) async throws {
        guard Self.validPhone(mobile) else { throw SmartLaundryError.invalidInput }
        _ = try await request("captcha", query: ["mobile": mobile, "type": "1"])
    }
    public func login(mobile: String, code: String) async throws -> SmartLaundryCredential {
        do { return try await loginCore(mobile: mobile, code: code) }
        catch { throw WUSTOperation.laundryLogin.outward(error) }
    }

    func loginCore(mobile: String, code: String) async throws -> SmartLaundryCredential {
        guard Self.validPhone(mobile), (4...8).contains(code.count),
              code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw SmartLaundryError.invalidInput }
        let data = try await request("login", body: ["mobile": mobile, "captcha": code])
        guard let result = data["data"] as? Object else { throw WUSTOperation.laundryLogin.badField(data["data"], "data", expected: Object.self) }
        if let flag = result["isTempToken"], (flag as? Bool) != false && integer(flag) != 0 {
            throw SmartLaundryError.verificationRequired
        }
        guard let token = result["token"] as? String else { throw WUSTOperation.laundryLogin.badField(result["token"], "token", expected: String.self) }
        return try SmartLaundryCredential(token: token, mobileID: mobileID)
    }
    private static func validPhone(_ value: String) -> Bool {
        value.count == 11 && value.first == "1" && value.utf8.allSatisfy { (48...57).contains($0) }
    }
    public func fetchNearbyStores(
        credential: SmartLaundryCredential, latitude: Double = 30.439405, longitude: Double = 114.268024,
        radiusMeters: Int = 2000, page: Int = 1, keyword: String = ""
    ) async throws -> [SmartLaundryStore] {
        do { return try await fetchNearbyStoresCore(credential: credential, latitude: latitude, longitude: longitude, radiusMeters: radiusMeters, page: page, keyword: keyword) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    func fetchNearbyStoresCore(
        credential: SmartLaundryCredential, latitude: Double = 30.439405, longitude: Double = 114.268024,
        radiusMeters: Int = 2000, page: Int = 1, keyword: String = ""
    ) async throws -> [SmartLaundryStore] {
        try await nearbyPage(credential: credential, latitude: latitude, longitude: longitude,
                             radiusMeters: radiusMeters, page: page, keyword: keyword).stores
    }
    public func fetchNearbyStorePage(
        credential: SmartLaundryCredential, latitude: Double = 30.439405, longitude: Double = 114.268024,
        radiusMeters: Int = 2000, page: Int = 1, keyword: String = "", excludingStoreIDs: Set<String> = []
    ) async throws -> SmartLaundryStorePage {
        do { return try await fetchNearbyStorePageCore(credential: credential, latitude: latitude, longitude: longitude, radiusMeters: radiusMeters, page: page, keyword: keyword, excludingStoreIDs: excludingStoreIDs) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    func fetchNearbyStorePageCore(
        credential: SmartLaundryCredential, latitude: Double = 30.439405, longitude: Double = 114.268024,
        radiusMeters: Int = 2000, page: Int = 1, keyword: String = "", excludingStoreIDs: Set<String> = []
    ) async throws -> SmartLaundryStorePage {
        func load(_ number: Int) async throws -> RawPage {
            try Task.checkCancellation()
            return try await nearbyPage(credential: credential, latitude: latitude, longitude: longitude,
                                        radiusMeters: radiusMeters, page: number, keyword: keyword)
        }
        let current = try await load(page)
        let stores = current.stores.filter { !excludingStoreIDs.contains($0.id) }
        func result(_ continuation: SmartLaundryStorePage.Continuation) -> SmartLaundryStorePage {
            SmartLaundryStorePage(page: page, rawCount: current.count, stores: stores, continuation: continuation)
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
        } catch let failure as WUSTFailure {
            try Task.checkCancellation()
            return result(.failed(.response(failure)))
        } catch let reason as WUSTFailureReason {
            try Task.checkCancellation()
            return result(.failed(.response(WUSTOperation.laundryDiscovery.failure(for: reason))))
        } catch let error as SmartLaundryError {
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
        let stores: [SmartLaundryStore]
    }
    private func storeID(_ store: Object) -> String? {
        (store["id"] as? String) ?? (store["id"] as? Int).map(String.init)
    }
    private func nearbyPage(credential: SmartLaundryCredential, latitude: Double, longitude: Double,
                            radiusMeters: Int, page: Int, keyword: String) async throws -> RawPage {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude),
              radiusMeters > 0, page > 0 else { throw SmartLaundryError.invalidInput }
        var query = ["lat": String(latitude), "lont": String(longitude), "scope": String(radiusMeters),
                     "page": String(page), "size": "50", "mode": "BA"]
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { query["keyword"] = term }
        let response = try await request("stores/near", query: query, credential: credential)
        guard let data = response["data"] as? Object else {
            throw WUSTOperation.laundryDiscovery.badField(response["data"], "data", expected: Object.self)
        }
        guard let stores = data["storeList"] as? [Object] else {
            throw WUSTOperation.laundryDiscovery.badField(data["storeList"], "storeList", expected: [Object].self)
        }
        var seen = Set<String>()
        let visible: [SmartLaundryStore] = try stores.compactMap { store in
            if store["storeInfo"] == nil || store["storeInfo"] is NSNull { return nil }
            guard let items = store["storeInfo"] as? [Object] else { throw WUSTOperation.laundryDiscovery.badField(store["storeInfo"], "storeInfo", expected: [Object].self) }
            let rows: [SmartLaundryStoreInfo] = try items.compactMap { item in
                guard let category = integer(item["category"]) else { throw WUSTOperation.laundryDiscovery.badField(item["category"], "storeInfo.category", expected: Int.self) }
                let values: (idle: Int, total: Int)
                do { values = try counts(item["access"], item["num"], "storeInfo.access", "storeInfo.num") }
                catch {
                    if category == 1 { throw error }
                    ParsingDiagnostics.recordFallback(error)
                    return nil
                }
                let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return SmartLaundryStoreInfo(category: category, name: name?.isEmpty == true ? nil : name,
                                      idle: values.idle, total: values.total,
                                      waitTime: integer(item["waitTime"]).flatMap { $0 >= 0 ? $0 : nil })
            }
            var idle = 0, total = 0
            for row in rows where row.isWasher {
                guard total <= Int.max - row.total else { throw WUSTOperation.laundryDiscovery.issue(.inconsistent, "storeInfo.total") }
                idle += row.idle
                total += row.total
            }
            guard total > 0 else { return nil }
            let id = storeID(store)
            guard let id, !id.isEmpty, let name = store["name"] as? String, !name.isEmpty else {
                throw WUSTOperation.laundryDiscovery.issue(.missing, "store.name")
            }
            guard seen.insert(id).inserted else { return nil }
            let distance = number(store["distance"]).flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
            return SmartLaundryStore(id: id, name: name, distanceMeters: distance, idleWashers: idle,
                              totalWashers: total, storeInfo: rows)
        }
        return RawPage(count: stores.count, ids: Set(stores.compactMap(storeID)), stores: visible)
    }
    public func fetchMachineGroups(storeID: String, credential: SmartLaundryCredential) async throws -> [SmartLaundryMachineGroup] {
        do { return try await fetchMachineGroupsCore(storeID: storeID, credential: credential) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    func fetchMachineGroupsCore(storeID: String, credential: SmartLaundryCredential) async throws -> [SmartLaundryMachineGroup] {
        guard !storeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SmartLaundryError.invalidInput }
        let query = ["storeId": storeID]
        let response = try await request("devices/reserve", query: query, credential: credential)
        do {
            return try reserveGroups(response)
        } catch let issue as WUSTFailure where issue.category == .data {
            try Task.checkCancellation()
            ParsingDiagnostics.recordFallback(issue)
            return try await fetchStoreMachineGroups(storeID: storeID, credential: credential)
        }
    }
    public func fetchStoreMachineGroups(storeID: String, credential: SmartLaundryCredential) async throws -> [SmartLaundryMachineGroup] {
        do { return try await fetchStoreMachineGroupsCore(storeID: storeID, credential: credential) }
        catch { throw WUSTOperation.laundryDiscovery.outward(error) }
    }

    func fetchStoreMachineGroupsCore(storeID: String, credential: SmartLaundryCredential) async throws -> [SmartLaundryMachineGroup] {
        guard !storeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SmartLaundryError.invalidInput }
        let query = ["storeId": storeID]
        let info = try await request("app/washer/store/info", query: query, credential: credential)
        let tags = try WUSTOperation.laundryDiscovery.required(info, "data.deviceTags", as: [Object].self)
        guard !tags.isEmpty else { throw WUSTOperation.laundryDiscovery.issue(.inconsistent, "data.deviceTags") }
        return try tags.map { tag in
            let values = try counts(tag["idleNum"], tag["totalNum"], "data.deviceTags.idleNum", "data.deviceTags.totalNum")
            return SmartLaundryMachineGroup(name: tag["deviceTypeName"] as? String ?? "未命名机型",
                                     idle: values.idle, total: values.total, waitMinutes: nil)
        }
    }
    private func reserveGroups(_ response: Object) throws -> [SmartLaundryMachineGroup] {
        let groups = try WUSTOperation.laundryDiscovery.required(response, "data.devices", as: [Object].self)
        return try groups.map { group in
            guard let device = group["device"] as? Object else {
                throw WUSTOperation.laundryDiscovery.badField(group["device"], "data.devices.device", expected: Object.self)
            }
            let values = try counts(device["free"], device["total"], "data.devices.device.free", "data.devices.device.total")
            return SmartLaundryMachineGroup(name: device["deviceTypeName"] as? String ?? "未命名机型",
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
        JSONScalar.integer(value)
    }
    func boolean(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        if let text = value as? String, let flag = Bool(text.lowercased()) { return flag }
        switch integer(value) {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }
    private func counts(_ available: Any?, _ capacity: Any?, _ idleKey: StaticString,
                        _ totalKey: StaticString) throws -> (idle: Int, total: Int) {
        let operation = WUSTOperation.laundryDiscovery
        guard let idle = integer(available) else { throw operation.badField(available, idleKey, expected: String.self) }
        guard let total = integer(capacity) else { throw operation.badField(capacity, totalKey, expected: String.self) }
        guard idle >= 0, idle <= total else { throw operation.issue(.inconsistent, idleKey) }
        return (idle, total)
    }
    func request(_ path: String, query: [String: String] = [:], credential: SmartLaundryCredential? = nil,
                         body: Object? = nil) async throws -> Object {
        var parts = URLComponents(string: "https://\(DeviceHosts.washerAPI)/api/v1/" + path)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw SmartLaundryError.invalidInput }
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
        let operation: WUSTOperation
        if credential == nil { operation = .laundryLogin }
        else if path == "orders/create" || path.hasSuffix("/cancel") || path == "payment/arguments" || path.hasPrefix("ble/") {
            operation = .laundryChange
        } else if path == "payment/methods" || path.hasPrefix("orders/") || path.hasPrefix("app/payment/") { operation = .laundryOrder }
        else { operation = .laundryDiscovery }
        let (bytes, response) = try await HTTPTransport().bounded(request, limit: 8_000_000, using: session, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw operation.issue(.unexpectedContent, "http") }
        if http.statusCode == 401 { throw SmartLaundryError.loginRequired }
        guard (200..<300).contains(http.statusCode) else { throw SmartLaundryError.http(http.statusCode) }
        do { try ParsingDiagnostics.validate(bytes, expecting: .json) }
        catch let reason as WUSTFailureReason { throw operation.issue(reason, "response") }
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: bytes) }
        catch { throw operation.issue(.format, "response") }
        if path.hasPrefix("ble/") {
            if let array = json as? [Object], path == "ble/command/acquire" { return ["data": array] }
            if let object = json as? Object, object["code"] == nil, object["data"] == nil,
               object["command"] != nil || object["errorCode"] != nil || object["deviceStatus"] != nil {
                return ["data": object]
            }
        }
        guard let result = json as? Object else { throw operation.issue(.type, "response") }
        guard let code = integer(result["code"]) else {
            throw operation.badField(result["code"], "code", expected: Int.self)
        }
        if code == 401 { throw SmartLaundryError.loginRequired }
        guard code == 0 || code == 200 else {
            Logger(subsystem: "WUSTFoundation", category: "SmartLaundry").error("Service rejected request")
            throw SmartLaundryError.rejected(code)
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
public struct SmartLaundryOrder: Identifiable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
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
    public var estimatedEndTime: Date? {
        guard status == 30 || status == 40, isPaused != true,
              let remainingSeconds, remainingSeconds > 0 else { return nil }
        return observedAt.addingTimeInterval(TimeInterval(remainingSeconds))
    }
    public var description: String { "SmartLaundryOrder(<redacted>)" }
    public var debugDescription: String { description }
}
extension SmartLaundryDiscovery {
    public func fetchRunningOrders(credential: SmartLaundryCredential) async throws -> [SmartLaundryOrder] {
        do { return try await fetchRunningOrdersCore(credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func fetchRunningOrdersCore(credential: SmartLaundryCredential) async throws -> [SmartLaundryOrder] {
        let response = try await request("orders/running", credential: credential)
        guard let rows = response["data"] as? [Object] else { throw WUSTOperation.laundryOrder.badField(response["data"], "data", expected: [Object].self) }
        var orders: [SmartLaundryOrder] = []
        var seen = Set<String>()
        for row in rows {
            try Task.checkCancellation()
            guard let id = orderField(row["orderId"]) else { throw WUSTOperation.laundryOrder.issue(.missing, "orderId") }
            guard seen.insert(id).inserted else { continue }
            let detail = try await orderDetail(id: id, credential: credential)
            orders.append(try orderSnapshot(detail, summary: row))
        }
        return orders
    }
    public func fetchHistoryOrders(credential: SmartLaundryCredential, page: Int = 1, size: Int = 10) async throws -> [SmartLaundryOrder] {
        do { return try await fetchHistoryOrdersCore(credential: credential, page: page, size: size) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func fetchHistoryOrdersCore(credential: SmartLaundryCredential, page: Int = 1, size: Int = 10) async throws -> [SmartLaundryOrder] {
        guard page > 0, size > 0 else { throw SmartLaundryError.invalidInput }
        let response = try await request("orders/history", query: ["page": String(page), "size": String(size)],
                                         credential: credential)
        guard let rows = response["data"] as? [Object] else { throw WUSTOperation.laundryOrder.badField(response["data"], "data", expected: [Object].self) }
        return try rows.map { try orderSnapshot($0) }
    }
    public func fetchOrderDetail(orderID: String, credential: SmartLaundryCredential) async throws -> SmartLaundryOrder {
        do { return try await fetchOrderDetailCore(orderID: orderID, credential: credential) }
        catch { throw WUSTOperation.laundryOrder.outward(error) }
    }

    func fetchOrderDetailCore(orderID: String, credential: SmartLaundryCredential) async throws -> SmartLaundryOrder {
        let detail = try await orderDetail(id: orderID, credential: credential)
        return try orderSnapshot(detail)
    }
    func orderDetail(id: String, credential: SmartLaundryCredential, includePrice: Bool = false) async throws -> Object {
        guard !id.isEmpty, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw SmartLaundryError.invalidInput }
        let response = try await request("orders/\(id)/detail", query: includePrice ? ["additional": "price"] : [:], credential: credential)
        guard let detail = response["data"] as? Object, orderField(detail["orderId"]) == id else {
            throw WUSTOperation.laundryOrder.issue(.inconsistent, "data.orderId")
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
    private func orderSnapshot(_ row: Object, summary: Object = [:]) throws -> SmartLaundryOrder {
        guard let id = orderField(row["orderId"]) else { throw WUSTOperation.laundryOrder.issue(.missing, "orderId") }
        func field(_ key: String) -> String? { orderField(row[key]) ?? orderField(summary[key]) }
        var created: Date?
        if let raw = row["createAt"] ?? summary["createAt"], !(raw is NSNull) {
            guard let text = orderField(raw), let date = JSONScalar.timestamp(text) else {
                throw WUSTOperation.laundryOrder.badField(raw, "createAt", expected: String.self)
            }
            created = date
        }
        var paused: Bool?
        if let flag = row["isPauseStatus"] ?? summary["isPauseStatus"], !(flag is NSNull) {
            guard let value = boolean(flag) else { throw WUSTOperation.laundryOrder.badField(flag, "isPauseStatus", expected: String.self) }
            paused = value
        }
        func optionalInteger(_ raw: Any?, _ key: StaticString) throws -> Int? {
            guard let raw, !(raw is NSNull) else { return nil }
            guard let value = integer(raw) else { throw WUSTOperation.laundryOrder.badField(raw, key, expected: String.self) }
            return value
        }
        return SmartLaundryOrder(id: id, storeName: field("storeName"), deviceID: field("deviceId"),
                          deviceNo: field("deviceNo"), deviceTypeName: field("deviceTypeName"),
                          status: try optionalInteger(row["status"], "status"), statusRemark: orderField(row["statusRemark"]),
                          createdAt: created, isPaused: paused,
                          remainingSeconds: try optionalInteger(row["remainTime"], "remainTime").flatMap { $0 >= 0 ? $0 : nil },
                          observedAt: Date())
    }
}

/// Only active calls are retained. No result or credential is cached after completion.
actor LaundryMutations {
    enum Resource: Hashable, Sendable { case device(String), order(String) }
    private struct Key: Hashable { let token: String; let resource: Resource }
    static let shared = LaundryMutations()
    private var active = Set<Key>()

    func perform<T: Sendable>(_ resource: Resource, for credential: SmartLaundryCredential,
                              _ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let key = Key(token: credential.token, resource: resource)
        guard active.insert(key).inserted else { throw WUSTFailureReason.business(.busy) }
        defer { active.remove(key) }
        return try await operation()
    }
}
