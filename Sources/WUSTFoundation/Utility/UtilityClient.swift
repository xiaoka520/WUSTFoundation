import Foundation
public struct UtilityDevice: Hashable, Sendable {
    public let id: String
    public init?(_ text: String) {
        guard let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), [DeviceHosts.utilityLink, DeviceHosts.utilityAPI].contains(host),
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              url.percentEncodedPath.hasPrefix("/q/1/") else { return nil }
        let digits = url.percentEncodedPath.dropFirst(5)
        guard (8...32).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        id = String(digits)
    }
}
public struct UtilityCredential: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let token: String
    public var description: String { "UtilityCredential(<redacted>)" }
    public var debugDescription: String { description }
    public init(token: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw UtilityClient.Failure.invalid
        }
        self.token = token
    }
    public init(from decoder: Decoder) throws {
        try self.init(token: decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}
public struct UtilityClient: Sendable {
    private let session: URLSession
    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }
    public enum Failure: LocalizedError {
        case rejected(Int), invalid
        case authentication(code: Int, sendingSMS: Bool, reason: String?)
        public var errorDescription: String? {
            switch self {
            case let .authentication(code, sendingSMS, reason):
                (sendingSMS ? String(localized: "短信发送失败") : String(localized: "登录失败"))
                    + (reason.map { "，" + $0 } ?? "") + "（\(code)）"
            case .rejected(-99): String(localized: "生活设备登录已失效，请重新登录。")
            case .rejected(let code): String(localized: "生活设备请求失败（\(code)）")
            case .invalid: String(localized: "无法读取生活设备返回的数据。")
            }
        }
    }
    private func request(_ path: String, query: [URLQueryItem] = [], body: [String: String]? = nil,
                         token: String? = nil) async throws -> Data {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = DeviceHosts.utilityAPI
        parts.path = "/api/v1" + path
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw Failure.invalid }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpShouldHandleCookies = false
        req.setValue("1,1", forHTTPHeaderField: "ApplicationType")
        req.setValue("3.1.12", forHTTPHeaderField: "VersionCode")
        req.setValue(DeviceHosts.utilityAgent, forHTTPHeaderField: "user-agent")
        req.setValue(token, forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        let response = try await HTTPTransport().send(req, using: session, redirect: .reject,
                                                      maximumResponseBytes: 1_048_576)
        guard (200..<300).contains(response.http.statusCode) else { throw Failure.invalid }
        return response.data
    }
    private struct Reply: Decodable {
        let data: Payload?
        struct Payload: Decodable {
            let al: Login?
            var device: Device?
            let payItems: [PaymentItem]?
            let prepay: Bool?
            struct PaymentItem: Decodable { let type: Int? }
            struct Login: Decodable { let token: String }
        }
    }
    public enum Payment: Int, Sendable, Hashable {
        case wallet = 91, paymentAgreement = 21
    }
    public struct Device: Decodable, Sendable {
        public fileprivate(set) var payments: [Payment] = []
        private enum CodingKeys: String, CodingKey { case name, ep, gene }
        public let name: String?
        public var merchantName: String? { ep?.name }
        private let ep: Merchant?
        private struct Merchant: Decodable, Sendable { let name: String? }
        public var isDispensing: Bool { gene.status == 1 }
        private let gene: Gene
        private struct Gene: Decodable, Sendable { let status: Int }
    }
    private func parse(_ data: Data) throws -> Reply.Payload? {
        return try JSONDecoder().decode(Reply.self, from: data).data
    }
    public func captcha(key: String) async throws -> Data {
        do { return try await captchaCore(key: key) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func captchaCore(key: String) async throws -> Data {
        try await request("/captcha/", query: [.init(name: "s", value: key),
            .init(name: "r", value: String(Int64(Date.now.timeIntervalSince1970 * 1000)))])
    }
    public func sendSMS(phone: String, answer: String, key: String) async throws {
        do { return try await sendSMSCore(phone: phone, answer: answer, key: key) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func sendSMSCore(phone: String, answer: String, key: String) async throws {
        let data = try await request("/acc/login/code", body: ["un": phone, "authCode": answer, "s": key])
        try checkCode(data, sendingSMS: true, privateValues: [phone, answer, key])
    }
    private func checkCode(_ data: Data, sendingSMS: Bool? = nil, privateValues: [String] = []) throws {
        struct ResponseCode: Decodable { let code: Int }
        struct Message: Decodable { let msg: String?; let message: String? }
        let decoder = JSONDecoder()
        let code = try decoder.decode(ResponseCode.self, from: data).code
        guard code != 0 else { return }
        guard let sendingSMS else { throw Failure.rejected(code) }
        let detail = try? decoder.decode(Message.self, from: data)
        let reason = [detail?.msg, detail?.message].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { text in
                !text.isEmpty && text.count <= 120 && text.rangeOfCharacter(from: .controlCharacters) == nil
                    && !privateValues.contains { !$0.isEmpty && text.contains($0) }
                    && !text.contains("://") && !text.contains("<") && !text.lowercased().contains("token")
            }
        throw Failure.authentication(code: code, sendingSMS: sendingSMS, reason: reason)
    }
    public func login(phone: String, sms: String) async throws -> UtilityCredential {
        do { return try await loginCore(phone: phone, sms: sms) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func loginCore(phone: String, sms: String) async throws -> UtilityCredential {
        let sign = UtilitySigner.loginSign(phone: phone, authCode: sms)
        guard !sign.isEmpty else { throw Failure.invalid }
        let data = try await request("/acc/login", query: [.init(name: "sign", value: sign)],
                                     body: ["un": phone, "authCode": sms])
        try checkCode(data, sendingSMS: false, privateValues: [phone, sms])
        guard let token = try parse(data)?.al?.token, !token.isEmpty else { throw Failure.invalid }
        return try UtilityCredential(token: token)
    }
    public func details(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        do { return try await detailsCore(device, credential: credential) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func detailsCore(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        try await fetchDevice("/ui/app/dev/home/1", device, credential, extra: [])
    }
    public func status(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        do { return try await statusCore(device, credential: credential) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func statusCore(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        try await fetchDevice("/ui/app/dev/status", device, credential, extra: [.init(name: "more", value: "false")])
    }
    private func fetchDevice(_ path: String, _ device: UtilityDevice, _ credential: UtilityCredential,
                             extra: [URLQueryItem]) async throws -> Device {
        let data = try await request(path, query: [.init(name: "did", value: device.id)] + extra,
                                     token: credential.token)
        try checkCode(data)
        guard let payload = try parse(data), var value = payload.device else { throw Failure.invalid }
        if payload.prepay == false {
            for item in payload.payItems ?? [] {
                if let type = item.type, let method = Payment(rawValue: type), !value.payments.contains(method) {
                    value.payments.append(method)
                }
            }
        }
        return value
    }
    public func startDispensing(_ device: UtilityDevice, payment: Payment, credential: UtilityCredential) async throws {
        do { return try await startDispensingCore(device, payment: payment, credential: credential) }
        catch { throw WUSTOperation.utilityChange.outward(error) }
    }

    func startDispensingCore(_ device: UtilityDevice, payment: Payment, credential: UtilityCredential) async throws {
        let current = try await details(device, credential: credential)
        guard !current.isDispensing, current.payments.contains(payment) else { throw Failure.invalid }
        try Task.checkCancellation()
        let data = try await request("/dev/start", query: [
            .init(name: "did", value: device.id), .init(name: "upgrade", value: "true"),
            .init(name: "ptype", value: String(payment.rawValue)), .init(name: "rcp", value: "false"),
            .init(name: "cnt", value: "1"), .init(name: "args", value: "")
        ], token: credential.token)
        try checkCode(data)
    }
    public func endDispensing(_ device: UtilityDevice, credential: UtilityCredential) async throws {
        do { return try await endDispensingCore(device, credential: credential) }
        catch { throw WUSTOperation.utilityChange.outward(error) }
    }

    func endDispensingCore(_ device: UtilityDevice, credential: UtilityCredential) async throws {
        let data = try await request("/dev/end", query: [
            .init(name: "did", value: device.id), .init(name: "rcp", value: "false")
        ], token: credential.token)
        try checkCode(data)
    }
}
