import Foundation

/// 一卡通登录、账务查询和业务提交失败的原因。
public enum CampusCardError: LocalizedError, Equatable {
    /// 页码应从 1 开始，每页条数必须为正数。
    case invalidTransactionPage
    /// 请填写失主姓名、学工号、领卡地址和联系电话，并检查各项长度。
    case invalidFoundCardRegistration
    /// 请输入非负的消费限额，最多保留两位小数且不超过 30 个字符。
    case invalidPaymentLimits
    /// 校园卡密码应为 6 位数字（0–9）。
    case invalidCardPassword
    /// 校园卡密码验证未通过。
    case passwordCheckFailed
    /// 请重新选择电表。
    case invalidSelection
    /// 未能确认默认电表，请刷新查看学校当前设置。
    case bindingUnconfirmed
    /// 请登录一卡通服务平台。
    case loginRequired
    /// 电费查询暂未开放。
    case serviceDisabled
    /// 未获取到已绑定的房间。
    case missingRoom
    /// 未获取到校园卡余额。
    case missingBalance
    /// 未获取到电表读数。
    case missingReading
    /// 登录失败，请检查学工号、校园卡密码和验证码。
    case loginFailed
    /// 一卡通未能完成请求。
    case rejected
    /// 响应状态码不符合接口约定。
    case httpStatus(Int)

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidTransactionPage: "页码应从 1 开始，每页条数必须为正数"
        case .invalidFoundCardRegistration: "请填写失主姓名、学工号、领卡地址和联系电话，并检查各项长度"
        case .invalidPaymentLimits: "请输入非负的消费限额，最多保留两位小数且不超过 30 个字符"
        case .invalidCardPassword: "校园卡密码应为 6 位数字（0–9）"
        case .passwordCheckFailed: "校园卡密码验证未通过"
        case .bindingUnconfirmed: "未能确认默认电表，请刷新查看学校当前设置"
        case .invalidSelection: "请重新选择电表"
        case .loginFailed: "登录失败，请检查学工号、校园卡密码和验证码"
        case .loginRequired: "请登录一卡通服务平台"
        case .serviceDisabled: "电费查询暂未开放"
        case .missingRoom: "未获取到已绑定的房间"
        case .missingBalance: "未获取到校园卡余额"
        case .missingReading: "未获取到电表读数"
        case .rejected: "一卡通未能完成请求"
        case .httpStatus(let status): "一卡通请求失败（HTTP \(status)）"
        }
    }
}

/// 指定房间的电量与余额快照，可区分返回余额和推算余额。
public struct CampusElectricityReading: Sendable, Equatable {
    /// 服务返回的位置地址。
    public let address: String
    /// 剩余电量，单位为度。
    public let quantity: Decimal?
    /// 电费单价，单位为元每度。
    public let price: Decimal?
    /// Actual electricity balance in yuan, if reported.
    public let balance: Decimal?
    /// Campus card balance in yuan, independent of the electricity balance.
    public let cardBalance: Decimal?

    /// 服务未返回电费余额时按余量及单价估算的金额，单位为元。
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
    /// 电费查询中当前层级的位置类型。
    public enum Kind: String, Decodable, CaseIterable, Sendable {
        /// 大区。
        case bigArea
        /// 区域。
        case area
        /// 楼栋。
        case building
        /// 单元。
        case unit
        /// 楼层。
        case level
        /// 房间。
        case room
        /// 子区域。
        case subArea
    }

    /// 当前记录所属的业务类型。
    public let kind: Kind
    /// 供界面展示的名称。
    public let name: String
    /// 服务返回的位置地址。
    public let address: String
    /// 当前位置是否已能直接查询电表。
    public var isMeter: Bool { next == nil }
    /// 完整位置及其上级信息共同构成该节点的标识。
    public var id: Self { self }

    /// A bookmark identifies a meter, not a login. Resolve it with the active client before use.
    public struct Bookmark: Codable, Sendable, Equatable {
        /// 服务返回的位置地址。
        public let address: String
        fileprivate let fields: [String: String]
    }

    /// 可供之后定位电表的书签，非电表节点无书签。
    public var bookmark: Bookmark? {
        isMeter ? Bookmark(address: address, fields: fields) : nil
    }

    // Config and the picker can return different display names or skip different levels.
    /// 以所属客户端和位置字段比较电表选项，忽略显示名差异。
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.fields == rhs.fields
    }

    /// 对位置所属的客户端及位置字段计算哈希值。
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
        let id: CampusCardScalar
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
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "CampusCardSessionSnapshot" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }

    init(accessToken: String, refreshToken: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }

    /// 从保存的数据还原一卡通会话凭证，仍需服务端核验。
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let access = try values.decode(String.self, forKey: .accessToken)
        let refresh = try values.decodeIfPresent(String.self, forKey: .refreshToken)
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) }
        }
        guard valid(access), refresh.map(valid) ?? true else { throw WUSTOperation.cardLogin.issue(.format, "session") }
        self.init(accessToken: access, refreshToken: refresh)
    }
}

/// One PC session. Discard the client and snapshot on logout or account switch.
public struct CampusCardClient: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let owner: UUID
    let revision = UUID()
    func belongsToSameSession(as other: Self) -> Bool { owner == other.owner }
    /// 当前会话或业务状态快照。
    public let snapshot: CampusCardSessionSnapshot
    private let session: URLSession
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "CampusCardClient" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }

    init(token: String, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.init(snapshot: .init(accessToken: token), session: session)
    }

    /// Restore without a network request. A business query validates the access token.
    public init(snapshot: CampusCardSessionSnapshot) {
        self.init(snapshot: snapshot, session: URLSession(configuration: .ephemeral))
    }

    init(snapshot: CampusCardSessionSnapshot, session: URLSession, owner: UUID = UUID()) {
        self.owner = owner
        self.snapshot = snapshot
        self.session = session
    }

    /// One on-demand exchange after loginRequired. Persist the returned pair together.
    public func renewed() async throws -> Self {
        do { return try await renewedCore() }
        catch { throw WUSTOperation.refresh.outward(error) }
    }

    func renewedCore() async throws -> Self {
        guard let refresh = snapshot.refreshToken else {
            throw WUSTFailureReason.campusCard(.noRefresh)
        }
        try Task.checkCancellation()
        let next: CampusCardSessionSnapshot = try await CampusCardHTTP(session: session)
            .post("auth/updateToken", ["refreshToken": refresh])
        guard next.refreshToken != nil else { throw WUSTOperation.refresh.issue(.missing, "refreshToken") }
        return Self(snapshot: next, session: session, owner: owner)
    }

    /// Independent of dormitory binding. A missing or masked balance is never zero.
    public func cardBalance() async throws -> Decimal {
        do { return try await cardBalanceCore() }
        catch { throw WUSTOperation.balance.outward(error) }
    }

    func cardBalanceCore() async throws -> Decimal {
        let info: UserInfo = try await post("user/info")
        guard let amount = info.user.balance.number else {
            throw WUSTOperation.balance.issue(.format, "resultData.user.balance")
        }
        return amount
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
        do { return try await electricityCore() }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func electricityCore() async throws -> CampusElectricityReading {
        guard let meter = try await defaultElectricityPath().last else { throw CampusCardError.missingRoom }
        return try await electricity(at: meter)
    }

    /// Read the school's current default as a picker path, or [] if there is no bound room.
    /// A failed request throws, so it cannot be mistaken for permission to bind a new default.
    public func defaultElectricityPath() async throws -> [CampusElectricityLocation] {
        do { return try await defaultElectricityPathCore() }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func defaultElectricityPathCore() async throws -> [CampusElectricityLocation] {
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
        do { return try await electricityLocationsCore(under: parent) }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func electricityLocationsCore(
        under parent: CampusElectricityLocation? = nil
    ) async throws -> [CampusElectricityLocation] {
        if parent == nil { try await checkElectricity() }
        return try await locationChoices(under: parent)
    }

    private func locationChoices(under parent: CampusElectricityLocation?) async throws -> [CampusElectricityLocation] {
        typealias Kind = CampusElectricityLocation.Kind
        let requested: Kind
        if let parent {
            guard parent.owner == owner, let next = parent.next else { throw CampusCardError.invalidSelection }
            requested = next
        } else {
            requested = .bigArea
        }
        let fields = parent?.fields ?? [:]
        var body = Self.locationBody(fields)
        body["locationType"] = requested.rawValue
        let page: LocationPage = try await post("utilities/location", body)
        let key = page.locationType.rawValue
        guard fields[key] == nil else { throw WUSTOperation.cardQuery.issue(.inconsistent, "locationType") }
        let next: Kind?
        if page.end {
            next = nil
        } else {
            guard let value = page.nextLocationType.flatMap(Kind.init(rawValue:)),
                  value != page.locationType, fields[value.rawValue] == nil else {
                throw WUSTOperation.cardQuery.issue(.inconsistent, "nextLocationType")
            }
            next = value
        }

        var seen = Set<String>()
        return try page.locationList.map { item in
            guard let id = item.id.text, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(id).inserted, !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WUSTOperation.cardQuery.issue(.inconsistent, "locationList")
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
        do { return try await electricityPathCore(for: bookmark) }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func electricityPathCore(for bookmark: CampusElectricityLocation.Bookmark) async throws -> [CampusElectricityLocation] {
        try await checkElectricity()
        return try await resolveElectricityPath(bookmark)
    }

    /// Use only during the same refresh as defaultElectricityPath(), which already
    /// checked service availability. Still resolve every choice on the current server.
    public func electricityPath(for bookmark: CampusElectricityLocation.Bookmark,
                                alongside primary: CampusElectricityLocation) async throws -> [CampusElectricityLocation] {
        do { return try await electricityPathCore(for: bookmark, alongside: primary) }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func electricityPathCore(for bookmark: CampusElectricityLocation.Bookmark,
                                alongside primary: CampusElectricityLocation) async throws -> [CampusElectricityLocation] {
        guard primary.owner == owner, primary.isMeter else { throw CampusCardError.invalidSelection }
        return try await resolveElectricityPath(bookmark)
    }

    private func resolveElectricityPath(_ bookmark: CampusElectricityLocation.Bookmark) async throws -> [CampusElectricityLocation] {
        var path: [CampusElectricityLocation] = []
        while path.count < CampusElectricityLocation.Kind.allCases.count {
            try Task.checkCancellation()
            let choices = try await locationChoices(under: path.last)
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
        do { return try await electricityCore(at: location) }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func electricityCore(at location: CampusElectricityLocation) async throws -> CampusElectricityReading {
        guard location.owner == owner, location.isMeter else { throw CampusCardError.invalidSelection }
        return try await meter(location.fields, address: location.address)
    }

    /// Changes the school-side default. Submit once, then verify the full location via config.
    /// If the outcome is uncertain, read the default again instead of replaying the write.
    public func bindElectricity(at location: CampusElectricityLocation) async throws {
        do { return try await bindElectricityCore(at: location) }
        catch { throw WUSTOperation.cardChange.outward(error) }
    }

    func bindElectricityCore(at location: CampusElectricityLocation) async throws {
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
        let account: CampusMeterAccount = try await post("utilities/account", Self.locationBody(fields))
        return try account.reading(address: address)
    }

    func post<T: Decodable>(_ path: String, _ body: [String: String] = [:]) async throws -> T {
        try await post(path, payload: body)
    }

    func post<T: Decodable>(_ path: String, payload: some Encodable) async throws -> T {
        try await CampusCardHTTP(session: session).post(path, payload, token: snapshot.accessToken)
    }

    /// 查询领取记录，不执行领取操作。
    public func fetchPickupRecords() async throws -> [CampusCardPickupRecord] {
        do { return try await pickupRecordsCore() }
        catch { throw WUSTOperation.pickupRecords.outward(error) }
    }

    /// 兼容旧调用。新代码请使用 fetchPickupRecords()。
    public func pickupRecords() async throws -> [CampusCardPickupRecord] {
        do { return try await fetchPickupRecords() }
        catch { throw WUSTOperation.pickupRecords.outward(error) }
    }

    func pickupRecordsCore() async throws -> [CampusCardPickupRecord] {
        let response: PickupResponse = try await CampusCardHTTP(session: session)
            .response("card/pickupList", [String: String](), token: snapshot.accessToken)
        return response.records
    }

    func postForStatus(_ path: String, _ body: [String: String]) async throws {
        let _: ResponseStatus = try await CampusCardHTTP(session: session)
            .response(path, body, token: snapshot.accessToken)
    }
}

struct CampusCardHTTP: Sendable {
    let session: URLSession

    func send(_ path: String, body: Data? = nil, token: String? = nil, transactionID: String? = nil) async throws -> Data {
        let url = URL(string: "https://ykt.wust.edu.cn/server/\(path)")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("zh-CN", forHTTPHeaderField: "V8-Language")
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue(transactionID, forHTTPHeaderField: "transactionId")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let trace = ParsingDiagnostics.trace
        let start = DispatchTime.now().uptimeNanoseconds
        let reads = ["user/info", "user/tradeListType", "user/tradeListConfig", "user/tradeListByPage",
                     "user/balanceTradeList", "card/pickupList"]
        let readOnly = (trace?.retry ?? 0) == 0 && reads.contains(path)
        let response = try await HTTPTransport().send(request, using: session, replay: readOnly ? .readOnly : .never,
                                                      redirect: .reject, maximumResponseBytes: 8_000_000)
        if let trace {
            trace.report(start: start, status: response.http.statusCode, expected: .json,
                         actual: ParsingDiagnostics.shape(response.data), mime: response.http.mimeType)
        }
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

    fileprivate func response<T: Decodable>(_ path: String, _ body: some Encodable, token: String?, transactionID: String? = nil) async throws -> T {
        let raw = try await send(path, body: JSONEncoder().encode(body), token: token, transactionID: transactionID)
        let operation: WUSTOperation = switch path {
        case "auth/updateToken": .refresh
        case "auth/getEncrypt", "auth/host/pcauth": .cardLogin
        case "user/info": T.self == Envelope<UserInfo>.self ? .balance : .cardQuery
        case "card/pickupList", "card/lossList": .pickupRecords
        case "user/tradeListType", "user/tradeListConfig", "user/tradeListByPage", "user/balanceTradeList": .transactions
        case "utilities/bind", "user/updateLimit", "user/updateFacePay", "user/password/check": .cardChange
        default: .cardQuery
        }
        let decoder = JSONDecoder()
        var data = raw
        do {
            try ParsingDiagnostics.validate(raw, expecting: .json)
            if let wrapped = try decoder.decode(Wrapper.self, from: raw).data {
                data = try CampusCardCipher().unwrap(wrapped)
            }
            return try decoder.decode(T.self, from: data)
        } catch let error as DecodingError {
            throw operation.decodingFailure(error, json: data)
        } catch let reason as WUSTFailureReason {
            throw operation.issue(reason, "response")
        }
    }

    private struct Wrapper: Decodable { let data: String? }
}

private struct ResponseStatus: Decodable {
    enum Keys: CodingKey { case success, code, message }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        guard try container.decode(Bool.self, forKey: .success) else {
            let code = try container.decodeIfPresent(CampusCardScalar.self, forKey: .code)
            let message = try container.decodeIfPresent(String.self, forKey: .message)
            if code?.text == "401" || message?.lowercased() == "token过期" {
                throw CampusCardError.loginRequired
            }
            throw CampusCardError.rejected
        }
    }
}

// Only pickupList reports a normal empty history as a failed request.
private struct PickupResponse: Decodable {
    let records: [CampusCardPickupRecord]
    init(from decoder: Decoder) throws {
        do {
            records = try Envelope<[CampusCardPickupRecord]?>(from: decoder).data ?? []
        } catch CampusCardError.rejected {
            let fields = try decoder.container(keyedBy: ResponseStatus.Keys.self)
            guard try fields.decodeIfPresent(String.self, forKey: .message) == "没有查询到历史记录" else {
                throw CampusCardError.rejected
            }
            records = []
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

struct CampusCardScalar: Decodable {
    let text: String?
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let string = try? value.decode(String.self) {
            text = string
        } else {
            text = NSDecimalNumber(decimal: try value.decode(Decimal.self)).stringValue
        }
    }

    var number: Decimal? {
        text.flatMap { JSONScalar.decimal($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}

private struct UserInfo: Decodable {
    struct User: Decodable { let balance: CampusCardScalar }
    let user: User
}
private struct Utility: Decodable {
    let utilityType: String?
    let enable: Bool?
    private enum CodingKeys: CodingKey { case utilityType, enable }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        utilityType = try fields.optionalWireText(forKey: .utilityType)
        enable = try fields.optionalFlag(forKey: .enable)
    }
}
private struct Config: Decodable {
    let location: [String: CampusCardScalar]?
    private enum Keys: CodingKey { case location }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        // Unused levels such as unit are null even after a successful binding.
        // Only location components are optional. Required monetary fields stay strict.
        location = try fields.decodeIfPresent([String: CampusCardScalar?].self, forKey: .location)?
            .compactMapValues { $0 }
    }
}

struct CampusMeterAccount: Decodable {
    struct Item: Decodable {
        let code: String?
        let unit: String?
        let value: CampusCardScalar?
    }
    let balance: CampusCardScalar?
    let templateList: [Item]?

    func reading(address: String) throws -> CampusElectricityReading {
        func value(_ code: String, _ unit: String, _ path: StaticString) throws -> Decimal? {
            let matches = templateList?.filter { $0.code == code && $0.unit == unit } ?? []
            guard matches.count <= 1 else { throw WUSTOperation.cardQuery.issue(.inconsistent, path) }
            guard let raw = matches.first?.value else { return nil }
            guard let parsed = raw.number else { throw WUSTOperation.cardQuery.issue(.format, path) }
            return parsed
        }
        let quantity = try value("quantity", "度", "templateList.quantity")
        let amount = try value("balance", "元", "templateList.balance")
        guard quantity != nil || amount != nil else { throw CampusCardError.missingReading }
        let price = try value("price", "元/度", "templateList.price")
        if let price, price < 0 { throw WUSTOperation.cardQuery.issue(.inconsistent, "templateList.price") }
        if let balance, balance.number == nil { throw WUSTOperation.cardQuery.issue(.format, "balance") }
        let card = try balance?.number ?? value("ykt_balance", "元", "templateList.ykt_balance")
        return CampusElectricityReading(address: address, quantity: quantity, price: price,
                                        balance: amount, cardBalance: card)
    }
}

// MARK: - Payment settings

/// 支付设置中区分实体卡与虚拟卡的选项。
public enum CampusCardPaymentCard: String, Sendable {
    /// 实体卡。
    case physical = "1"
    /// 虚拟卡。
    case virtual = "2"
}

/// Both limits are expressed in yuan.
public struct CampusCardPaymentLimits: Sendable, Equatable {
    /// 单笔支付限额，单位为元。
    public let perTransaction: Decimal
    /// 单日累计支付限额，单位为元。
    public let daily: Decimal
}

/// 人脸支付及实体卡、虚拟卡的设置快照。
public struct CampusCardPaymentSettings: Sendable, Equatable {
    /// nil when the service hides the setting for this account.
    public let facePayEnabled: Bool?
    /// 实体卡的支付限额。
    public let physicalCard: CampusCardPaymentLimits?
    /// 虚拟卡的支付限额。
    public let virtualCard: CampusCardPaymentLimits?
}

extension CampusCardClient {
    /// 读取当前支付设置。修改限额或支付方式需另行提交。
    public func paymentSettings() async throws -> CampusCardPaymentSettings {
        do { return try await paymentSettingsCore() }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func paymentSettingsCore() async throws -> CampusCardPaymentSettings {
        let info: PaymentInfo = try await post("user/info")
        return try await CampusCardPaymentSettings(
            facePayEnabled: facePayEnabled(),
            physicalCard: info.user.limits(for: .physical),
            virtualCard: info.user.limits(for: .virtual)
        )
    }

    /// Read only the face payment switch. A hidden switch returns nil.
    public func facePayEnabled() async throws -> Bool? {
        do { return try await facePayEnabledCore() }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func facePayEnabledCore() async throws -> Bool? {
        let config: PayConfig = try await post("user/payConfig")
        return config.facePayDisable == true ? nil : config.facePayEnable
    }

    /// Read only the requested card's limits without querying face payment.
    public func paymentLimits(for card: CampusCardPaymentCard) async throws -> CampusCardPaymentLimits? {
        do { return try await paymentLimitsCore(for: card) }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func paymentLimitsCore(for card: CampusCardPaymentCard) async throws -> CampusCardPaymentLimits? {
        let info: PaymentInfo = try await post("user/info")
        return try info.user.limits(for: card)
    }

    /// Replaces both limits for the selected card in yuan. No automatic retry.
    public func updatePaymentLimits(
        for card: CampusCardPaymentCard, perTransaction: Decimal, daily: Decimal
    ) async throws {
        do { return try await updatePaymentLimitsCore(for: card, perTransaction: perTransaction, daily: daily) }
        catch { throw WUSTOperation.cardChange.outward(error) }
    }

    func updatePaymentLimitsCore(
        for card: CampusCardPaymentCard, perTransaction: Decimal, daily: Decimal
    ) async throws {
        func amount(_ value: Decimal) throws -> String {
            let text = NSDecimalNumber(decimal: value).stringValue
            guard value.isFinite, text.count <= 30,
                  text.range(of: #"^[0-9]+(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil
            else { throw CampusCardError.invalidPaymentLimits }
            return text
        }
        let body = try ["type": card.rawValue, "maxAmt": amount(perTransaction), "maxAmtTotal": amount(daily)]
        try await postForStatus("user/updateLimit", body)
    }

    /// Verify the campus card password once before enabling face payments.
    public func enableFacePay(password: String) async throws {
        do { return try await enableFacePayCore(password: password) }
        catch { throw WUSTOperation.cardChange.outward(error) }
    }

    func enableFacePayCore(password: String) async throws {
        guard CampusCardLogin.isValidPassword(password) else { throw CampusCardError.invalidCardPassword }
        let http = CampusCardHTTP(session: session)
        let token = snapshot.accessToken
        let context: CampusCardEncryptionContext = try await http.post("auth/getEncrypt", ["pc": true], token: token)
        let payload = try JSONEncoder().encode(["password": password])
        let params = try CampusCardCipher().seal(payload, publicKey: context.publicKey)
        do {
            let _: ResponseStatus = try await http.response(
                "user/password/check", ["id": context.id, "params": params], token: token
            )
        } catch CampusCardError.rejected {
            throw CampusCardError.passwordCheckFailed
        }
        try await setFacePay(true)
    }

    /// Call only after the user confirms disabling face payments.
    public func disableFacePay() async throws {
        do { return try await disableFacePayCore() }
        catch { throw WUSTOperation.cardChange.outward(error) }
    }

    func disableFacePayCore() async throws {
        try await setFacePay(false)
    }

    private func setFacePay(_ enabled: Bool) async throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let id: String = try await post("consume/transaction", ["datetime": formatter.string(from: Date())])
        guard !id.isEmpty, id.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw WUSTOperation.cardQuery.issue(.format, "cardId")
        }
        try Task.checkCancellation()
        let _: ResponseStatus = try await CampusCardHTTP(session: session).response(
            "user/updateFacePay", ["facePayEnable": enabled], token: snapshot.accessToken, transactionID: id
        )
    }
}

private struct PayConfig: Decodable {
    let facePayDisable, facePayEnable: Bool?
}

private struct PaymentInfo: Decodable {
    let user: User

    struct User: Decodable {
        let cardStatus, qrcodeStatus: CardStatus?
        let maxAmtCard, maxAmtTotalCard, maxAmtQrcode, maxAmtTotalQrcode: CampusCardScalar?

        func limits(for card: CampusCardPaymentCard) throws -> CampusCardPaymentLimits? {
            switch card {
            case .physical: try limits(cardStatus, maxAmtCard, maxAmtTotalCard)
            case .virtual: try limits(qrcodeStatus, maxAmtQrcode, maxAmtTotalQrcode)
            }
        }

        private func limits(_ status: CardStatus?, _ single: CampusCardScalar?, _ total: CampusCardScalar?) throws -> CampusCardPaymentLimits? {
            guard status?.visible == true else { return nil }
            guard let perTransaction = single?.number, let daily = total?.number else {
                throw WUSTOperation.cardQuery.issue(.format, "limits")
            }
            return CampusCardPaymentLimits(perTransaction: perTransaction, daily: daily)
        }
    }

    /// The PC page tests the status directly for JavaScript truthiness.
    struct CardStatus: Decodable {
        let visible: Bool

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let flag = try? value.decode(Bool.self) {
                visible = flag
            } else if let number = try? value.decode(Int.self) {
                visible = number != 0
            } else {
                visible = try !value.decode(String.self).isEmpty
            }
        }
    }
}
