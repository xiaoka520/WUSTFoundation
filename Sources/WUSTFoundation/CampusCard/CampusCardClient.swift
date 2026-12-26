import Foundation

public enum CampusCardError: LocalizedError, Equatable {
    case invalidSelection, bindingUnconfirmed
    case loginRequired, serviceDisabled, missingRoom, missingBalance, missingReading
    case loginFailed, invalidResponse, rejected, httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .bindingUnconfirmed: "未能确认默认电表，请刷新查看学校当前设置"
        case .invalidSelection: "请重新选择电表"
        case .loginFailed: "登录失败，请检查学工号、校园卡密码和验证码"
        case .loginRequired: "请登录一卡通服务平台"
        case .serviceDisabled: "电费查询暂未开放"
        case .missingRoom: "未获取到已绑定的房间"
        case .missingBalance: "未获取到校园卡余额"
        case .missingReading: "未获取到电表读数"
        case .invalidResponse: "一卡通返回的数据格式异常"
        case .rejected: "一卡通未能完成查询"
        case .httpStatus(let status): "一卡通请求失败（HTTP \(status)）"
        }
    }
}

public struct CampusElectricityReading: Sendable, Equatable {
    public let address: String
    public let quantity: Decimal?
    public let price: Decimal?
    /// Actual electricity balance in yuan, if reported.
    public let balance: Decimal?
    /// Campus card balance in yuan, independent of the electricity balance.
    public let cardBalance: Decimal?

    public var estimatedBalance: Decimal? {
        guard balance == nil, let quantity, let price, price > 0 else { return nil }
        var value = quantity * price
        var result = Decimal()
        NSDecimalRound(&result, &value, 2, .plain)
        return result
    }
}

/// A server-provided choice. Each choice carries its ancestors and belongs to one login.
public struct CampusElectricityLocation: Sendable, Hashable, Identifiable {
    public enum Kind: String, Decodable, CaseIterable, Sendable {
        case bigArea, area, building, unit, level, room, subArea
    }

    public let kind: Kind
    public let name: String
    public let address: String
    public var isMeter: Bool { next == nil }
    public var id: Self { self }

    /// A bookmark identifies a meter, not a login. Resolve it with the active client before use.
    public struct Bookmark: Codable, Sendable, Equatable {
        public let address: String
        fileprivate let fields: [String: String]
    }

    public var bookmark: Bookmark? {
        isMeter ? Bookmark(address: address, fields: fields) : nil
    }

    // Config and the picker can return different display names or skip different levels.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.fields == rhs.fields
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(owner)
        hasher.combine(fields)
    }

    fileprivate let owner: UUID
    fileprivate let fields: [String: String]
    fileprivate let names: [String: String]
    fileprivate let next: Kind?
}

private struct LocationPage: Decodable {
    struct Item: Decodable {
        let id: Scalar
        let name: String
    }
    let locationType: CampusElectricityLocation.Kind
    let nextLocationType: String?
    let end: Bool
    let locationList: [Item]
}

/// Sensitive PC credentials. Store only in the account's protected Keychain item.
public struct CampusCardSessionSnapshot: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let accessToken: String
    fileprivate let refreshToken: String?
    public var description: String { "CampusCardSessionSnapshot" }
    public var debugDescription: String { description }

    init(accessToken: String, refreshToken: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let access = try values.decode(String.self, forKey: .accessToken)
        let refresh = try values.decodeIfPresent(String.self, forKey: .refreshToken)
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) }
        }
        guard valid(access), refresh.map(valid) ?? true else { throw CampusCardError.invalidResponse }
        self.init(accessToken: access, refreshToken: refresh)
    }
}

/// One PC session. Discard the client and snapshot on logout or account switch.
public struct CampusCardClient: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let owner = UUID()
    public let snapshot: CampusCardSessionSnapshot
    private let session: URLSession
    public var description: String { "CampusCardClient" }
    public var debugDescription: String { description }

    init(token: String, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.init(snapshot: .init(accessToken: token), session: session)
    }

    /// Restore without a network request. A business query validates the access token.
    public init(snapshot: CampusCardSessionSnapshot) {
        self.init(snapshot: snapshot, session: URLSession(configuration: .ephemeral))
    }

    init(snapshot: CampusCardSessionSnapshot, session: URLSession) {
        self.snapshot = snapshot
        self.session = session
    }

    /// One on-demand exchange after loginRequired. Persist the returned pair together.
    public func renewed() async throws -> Self {
        guard let refresh = snapshot.refreshToken else { throw CampusCardError.loginRequired }
        try Task.checkCancellation()
        let next: CampusCardSessionSnapshot = try await CampusCardHTTP(session: session)
            .post("auth/updateToken", ["refreshToken": refresh])
        guard next.refreshToken != nil else { throw CampusCardError.invalidResponse }
        return Self(snapshot: next, session: session)
    }

    /// Independent of dormitory binding. A missing or masked balance is never zero.
    public func cardBalance() async throws -> Decimal {
        let info: UserInfo = try await post("user/info")
        guard let value = info.user?.balance?.number else { throw CampusCardError.missingBalance }
        return value
    }

    private static let electric = ["utilityType": "electric", "appId": "electric"]

    private func checkElectricity() async throws {
        let types: [Utility] = try await post("utilities/typeList")
        guard types.contains(where: { $0.utilityType == "electric" && $0.enable == true }) else {
            throw CampusCardError.serviceDisabled
        }
    }

    /// Query the bound meter without changing any selection or binding.
    public func electricity() async throws -> CampusElectricityReading {
        guard let meter = try await defaultElectricityPath().last else { throw CampusCardError.missingRoom }
        return try await electricity(at: meter)
    }

    /// Read the school's current default as a picker path, or [] if there is no bound room.
    /// A failed request throws, so it cannot be mistaken for permission to bind a new default.
    public func defaultElectricityPath() async throws -> [CampusElectricityLocation] {
        try await checkElectricity()
        let config: Config = try await post("utilities/config", Self.electric)
        guard let location = config.location, let room = location["room"]?.text,
              !room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let kinds = CampusElectricityLocation.Kind.allCases
        let selected = kinds.filter { !(location[$0.rawValue]?.text ?? "").isEmpty }
        var fields = [String: String]()
        var names = [String: String]()
        var address = ""
        var path = [CampusElectricityLocation]()
        for kind in kinds {
            let key = kind.rawValue
            let name = location[key + "Name"]?.text ?? ""
            address += name
            guard let id = location[key]?.text, !id.isEmpty else { continue }
            fields[key] = id
            names[key] = name
            let next = selected.dropFirst(path.count + 1).first
            path.append(CampusElectricityLocation(kind: kind, name: name.isEmpty ? id : name,
                                                  address: address.isEmpty ? id : address,
                                                  owner: owner, fields: fields, names: names, next: next))
        }
        return path
    }

    /// Start with nil. Pass a returned nonterminal choice to load its children.
    /// The server can skip levels (e.g. requesting unit may return level).
    public func electricityLocations(
        under parent: CampusElectricityLocation? = nil
    ) async throws -> [CampusElectricityLocation] {
        typealias Kind = CampusElectricityLocation.Kind
        let requested: Kind
        if let parent {
            guard parent.owner == owner, let next = parent.next else { throw CampusCardError.invalidSelection }
            requested = next
        } else {
            try await checkElectricity()
            requested = .bigArea
        }
        let fields = parent?.fields ?? [:]
        var body = Self.locationBody(fields)
        body["locationType"] = requested.rawValue
        let page: LocationPage = try await post("utilities/location", body)
        let key = page.locationType.rawValue
        guard fields[key] == nil else { throw CampusCardError.invalidResponse }
        let next: Kind?
        if page.end {
            next = nil
        } else {
            guard let value = page.nextLocationType.flatMap(Kind.init(rawValue:)),
                  value != page.locationType, fields[value.rawValue] == nil else {
                throw CampusCardError.invalidResponse
            }
            next = value
        }

        var seen = Set<String>()
        return try page.locationList.map { item in
            guard let id = item.id.text, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(id).inserted, !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CampusCardError.invalidResponse
            }
            var path = fields
            path[key] = id
            var names = parent?.names ?? [:]
            names[key] = item.name
            return CampusElectricityLocation(kind: page.locationType, name: item.name,
                                             address: (parent?.address ?? "") + item.name,
                                             owner: owner, fields: path, names: names, next: next)
        }
    }

    /// Resolve only server-offered choices. Never bind, guess by display name or reuse an old owner.
    public func electricityPath(for bookmark: CampusElectricityLocation.Bookmark) async throws -> [CampusElectricityLocation] {
        var path: [CampusElectricityLocation] = []
        while path.count < CampusElectricityLocation.Kind.allCases.count {
            try Task.checkCancellation()
            let choices = try await electricityLocations(under: path.last)
            guard let match = choices.first(where: {
                $0.fields.allSatisfy { bookmark.fields[$0.key] == $0.value }
            }) else { throw CampusCardError.invalidSelection }
            path.append(match)
            if match.isMeter {
                guard match.fields == bookmark.fields else { throw CampusCardError.invalidSelection }
                return path
            }
        }
        throw CampusCardError.invalidSelection
    }

    /// Read a terminal selection without changing the school's default binding.
    public func electricity(at location: CampusElectricityLocation) async throws -> CampusElectricityReading {
        guard location.owner == owner, location.isMeter else { throw CampusCardError.invalidSelection }
        return try await meter(location.fields, address: location.address)
    }

    /// Changes the school-side default. Submit once, then verify the full location via config.
    /// If the outcome is uncertain, read the default again instead of replaying the write.
    public func bindElectricity(at location: CampusElectricityLocation) async throws {
        guard location.owner == owner, location.isMeter, location.fields["room"] != nil else {
            throw CampusCardError.invalidSelection
        }
        var body = Self.locationBody(location.fields)
        for kind in CampusElectricityLocation.Kind.allCases {
            body[kind.rawValue + "Name"] = location.names[kind.rawValue] ?? ""
        }
        try Task.checkCancellation()
        let http = CampusCardHTTP(session: session)
        do {
            let _: ResponseStatus = try await http.response("utilities/bind", body, token: snapshot.accessToken)
        } catch CampusCardError.loginRequired {
            throw CampusCardError.loginRequired
        } catch CampusCardError.rejected {
            throw CampusCardError.rejected
        } catch {
            try Task.checkCancellation()
            throw CampusCardError.bindingUnconfirmed
        }

        // A failure after the server accepted the write must not trigger a login-and-retry.
        do {
            let config: Config = try await post("utilities/config", Self.electric)
            guard let saved = config.location, CampusElectricityLocation.Kind.allCases.allSatisfy({
                (saved[$0.rawValue]?.text ?? "") == (location.fields[$0.rawValue] ?? "")
            }) else { throw CampusCardError.bindingUnconfirmed }
        } catch {
            try Task.checkCancellation()
            throw CampusCardError.bindingUnconfirmed
        }
    }

    private static func locationBody(_ fields: [String: String]) -> [String: String] {
        var body = electric
        for kind in CampusElectricityLocation.Kind.allCases {
            body[kind.rawValue] = fields[kind.rawValue] ?? ""
        }
        return body
    }

    private func meter(_ fields: [String: String], address: String) async throws -> CampusElectricityReading {
        let account: Account = try await post("utilities/account", Self.locationBody(fields))
        return try account.reading(address: address)
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: String] = [:]) async throws -> T {
        try await CampusCardHTTP(session: session).post(path, body, token: snapshot.accessToken)
    }
}

struct CampusCardHTTP: Sendable {
    let session: URLSession

    func send(_ path: String, body: Data? = nil, token: String? = nil) async throws -> Data {
        let url = URL(string: "https://ykt.wust.edu.cn/server/\(path)")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("zh-CN", forHTTPHeaderField: "V8-Language")
        request.setValue(token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let response = try await HTTPTransport().send(request, using: session, redirect: .reject)
        switch response.http.statusCode {
        case 401: throw CampusCardError.loginRequired
        case 200: break
        case let status: throw CampusCardError.httpStatus(status)
        }
        return response.data
    }

    func post<T: Decodable>(_ path: String, _ body: some Encodable, token: String? = nil) async throws -> T {
        let envelope: Envelope<T> = try await response(path, body, token: token)
        return envelope.data
    }

    fileprivate func response<T: Decodable>(_ path: String, _ body: some Encodable, token: String?) async throws -> T {
        let raw = try await send(path, body: JSONEncoder().encode(body), token: token)
        let decoder = JSONDecoder()
        do {
            var data = raw
            if let wrapped = try decoder.decode(Wrapper.self, from: raw).data {
                data = try CampusCardCipher().unwrap(wrapped)
            }
            return try decoder.decode(T.self, from: data)
        } catch is DecodingError {
            throw CampusCardError.invalidResponse
        }
    }

    private struct Wrapper: Decodable { let data: String? }
}

private struct ResponseStatus: Decodable {
    enum Keys: CodingKey { case success, code, message }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        guard try container.decode(Bool.self, forKey: .success) else {
            let code = try? container.decode(Scalar.self, forKey: .code)
            let message = try? container.decode(String.self, forKey: .message)
            if code?.text == "401" || message?.lowercased() == "token过期" {
                throw CampusCardError.loginRequired
            }
            throw CampusCardError.rejected
        }
    }
}

private struct Envelope<T: Decodable>: Decodable {
    let data: T
    enum Keys: CodingKey { case resultData }
    init(from decoder: Decoder) throws {
        _ = try ResponseStatus(from: decoder)
        let container = try decoder.container(keyedBy: Keys.self)
        data = try container.decode(T.self, forKey: .resultData)
    }
}

private struct Scalar: Decodable {
    let text: String?
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let string = try? value.decode(String.self) {
            text = string
        } else {
            text = (try? value.decode(Decimal.self)).map { NSDecimalNumber(decimal: $0).stringValue }
        }
    }

    var number: Decimal? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.range(of: #"^-?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let number = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")),
              number.isFinite else { return nil }
        return number
    }
}

private struct UserInfo: Decodable {
    struct User: Decodable { let balance: Scalar? }
    let user: User?
}
private struct Utility: Decodable {
    let utilityType: String?
    let enable: Bool?
}
private struct Config: Decodable {
    let location: [String: Scalar]?
}

private struct Account: Decodable {
    struct Item: Decodable {
        let code: String?
        let unit: String?
        let value: Scalar?
    }
    let balance: Scalar?
    let templateList: [Item]?

    func reading(address: String) throws -> CampusElectricityReading {
        func value(_ code: String, _ unit: String) -> Decimal? {
            templateList?.first { $0.code == code && $0.unit == unit }?.value?.number
        }
        let quantity = value("quantity", "度")
        let amount = value("balance", "元")
        guard quantity != nil || amount != nil else { throw CampusCardError.missingReading }
        return CampusElectricityReading(address: address, quantity: quantity, price: value("price", "元/度"),
                                        balance: amount, cardBalance: balance?.number ?? value("ykt_balance", "元"))
    }
}
