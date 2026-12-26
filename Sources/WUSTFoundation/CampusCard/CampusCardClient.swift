import Foundation

public enum CampusCardError: LocalizedError, Equatable {
    case loginRequired, serviceDisabled, missingRoom, missingBalance, missingReading
    case loginFailed, invalidResponse, rejected, httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .loginFailed: "登录失败，请检查学工号、校园卡密码和验证码"
        case .loginRequired: "请登录一校通服务平台"
        case .serviceDisabled: "电费查询暂未开放"
        case .missingRoom: "未获取到已绑定的房间"
        case .missingBalance: "未获取到校园卡余额"
        case .missingReading: "未获取到电表读数"
        case .invalidResponse: "一校通返回的数据格式异常"
        case .rejected: "一校通未能完成查询"
        case .httpStatus(let status): "一校通请求失败（HTTP \(status)）"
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

/// One in-memory PC login. Discard the client on logout or account switch.
public struct CampusCardClient: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let token: String
    private let session: URLSession
    public var description: String { "CampusCardClient" }
    public var debugDescription: String { description }

    init(token: String, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.token = token
        self.session = session
    }

    /// Independent of dormitory binding. A missing or masked balance is never zero.
    public func cardBalance() async throws -> Decimal {
        let info: UserInfo = try await post("user/info")
        guard let value = info.user?.balance?.number else { throw CampusCardError.missingBalance }
        return value
    }

    /// Reads only the current bound meter. No binding changes or payment requests.
    public func electricity() async throws -> CampusElectricityReading {
        let types: [Utility] = try await post("utilities/typeList")
        guard types.contains(where: { $0.utilityType == "electric" && $0.enable == true }) else {
            throw CampusCardError.serviceDisabled
        }
        var body = ["utilityType": "electric", "appId": "electric"]
        let config: Config = try await post("utilities/config", body)
        guard let location = config.location, let room = location["room"]?.text,
              !room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CampusCardError.missingRoom
        }
        let fields = ["bigArea", "area", "building", "unit", "level", "room", "subArea"]
        for key in fields { body[key] = location[key]?.text ?? "" }
        let address = fields.compactMap { location[$0 + "Name"]?.text }.joined()
        let account: Account = try await post("utilities/account", body)
        return try account.reading(address: address.isEmpty ? room : address)
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: String] = [:]) async throws -> T {
        try await CampusCardHTTP(session: session).post(path, body, token: token)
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
        let raw = try await send(path, body: JSONEncoder().encode(body), token: token)
        let decoder = JSONDecoder()
        do {
            var data = raw
            if let wrapped = try decoder.decode(Wrapper.self, from: raw).data {
                data = try CampusCardCipher().unwrap(wrapped)
            }
            return try decoder.decode(Envelope<T>.self, from: data).data
        } catch is DecodingError {
            throw CampusCardError.invalidResponse
        }
    }

    private struct Wrapper: Decodable { let data: String? }
}

private struct Envelope<T: Decodable>: Decodable {
    let data: T
    enum Keys: CodingKey { case success, resultData, code }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        guard try container.decode(Bool.self, forKey: .success) else {
            let code = try? container.decode(Scalar.self, forKey: .code)
            throw code?.text == "401" ? CampusCardError.loginRequired : CampusCardError.rejected
        }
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
