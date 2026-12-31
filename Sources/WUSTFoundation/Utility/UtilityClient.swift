import Foundation
/// 从扫码文本取得的生活设备标识。
public struct UtilityDevice: Hashable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 从扫码文字提取设备标识，无法识别时返回空值。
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
/// 生活设备登录凭证，需按账号安全保存。
public struct UtilityCredential: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let token: String
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "UtilityCredential(<redacted>)" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
    /// 从账号令牌构造凭证，拒绝无效内容。
    public init(token: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw UtilityClient.Failure.invalid
        }
        self.token = token
    }
    /// 从已保存的令牌记录解码凭证，仍需校验服务端会话。
    public init(from decoder: Decoder) throws {
        try self.init(token: decoder.singleValueContainer().decode(String.self))
    }
    /// 将凭证编码供安全存储，编码结果含敏感信息。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}
/// 管理生活设备登录、状态查询和使用操作。
public struct UtilityClient: Sendable {
    private let session: URLSession
    /// 指定设备登录和查询共用的网络会话，默认使用临时配置。
    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }
    /// 生活设备登录失败或服务端拒绝操作的具体原因。
    public enum Failure: LocalizedError {
        /// 请求未被接受，关联值为服务返回的业务状态码。
        case rejected(Int)
        /// 响应数据无法通过校验。
        case invalid
        /// 设备服务认证失败，保留错误码、是否处于短信发送阶段及可选原因。
        case authentication(code: Int, sendingSMS: Bool, reason: String?)
        /// 供调用方展示的本地化错误说明。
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
        try response.validate(statuses: 200..<300, requestedURL: url)
        return response.data
    }
    private struct Reply: Decodable {
        let data: Payload?
        struct Payload: Decodable {
            let al: Login?
            var device: Device?
            let payItems: [PaymentItem]?
            let prepay: Bool?
            private enum CodingKeys: CodingKey { case al, device, payItems, prepay }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                al = try fields.decodeIfPresent(Login.self, forKey: .al)
                device = try fields.decodeIfPresent(Device.self, forKey: .device)
                payItems = try fields.decodeIfPresent([PaymentItem].self, forKey: .payItems)
                prepay = try fields.optionalFlag(forKey: .prepay)
            }
            struct PaymentItem: Decodable { let type: FlexibleInteger }
            struct Login: Decodable { let token: String }
        }
    }
    /// 当前版本支持的支付方式，未知代码可从设备原始支付选项读取。
    public enum Payment: Int, Sendable, Hashable {
        /// 使用钱包支付。
        case wallet = 91
        /// 使用已签约的支付方式。
        case paymentAgreement = 21
    }
    /// 生活设备的商户、支付选项和状态快照。
    public struct Device: Decodable, Sendable {
        /// 客户端可识别的支付方式。
        public fileprivate(set) var payments: [Payment] = []
        private enum CodingKeys: String, CodingKey { case name, ep, gene }
        /// 供界面展示的名称。
        public let name: String?
        /// 商户展示名称。
        public var merchantName: String? { ep?.name }
        private let ep: Merchant?
        private struct Merchant: Decodable, Sendable { let name: String? }
        /// 原始支付方式包含当前版本尚未支持的值，不能直接用于发起支付。
        public fileprivate(set) var paymentCodes: [Int] = []
        /// 仅 0 和 1 分别表示空闲和正在出水。其他状态禁止启动。
        public var statusCode: Int { gene.status.value }
        /// 设备当前是否正在出水。
        public var isDispensing: Bool { statusCode == 1 }
        private let gene: Gene
        private struct Gene: Decodable, Sendable { let status: FlexibleInteger }
    }
    private func parse(_ data: Data) throws -> Reply.Payload? {
        return try JSONDecoder().decode(Reply.self, from: data).data
    }
    /// 获取与当前验证标识关联的图片验证码。
    public func captcha(key: String) async throws -> Data {
        do { return try await captchaCore(key: key) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func captchaCore(key: String) async throws -> Data {
        try await request("/captcha/", query: [.init(name: "s", value: key),
            .init(name: "r", value: String(Int64(Date.now.timeIntervalSince1970 * 1000)))])
    }
    /// 提交图片验证码和对应标识以申请短信验证码。
    public func sendSMS(phone: String, answer: String, key: String) async throws {
        do { return try await sendSMSCore(phone: phone, answer: answer, key: key) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func sendSMSCore(phone: String, answer: String, key: String) async throws {
        let data = try await request("/acc/login/code", body: ["un": phone, "authCode": answer, "s": key])
        try checkCode(data, sendingSMS: true, privateValues: [phone, answer, key])
    }
    private func checkCode(_ data: Data, sendingSMS: Bool? = nil, privateValues: [String] = []) throws {
        struct ResponseCode: Decodable { let code: FlexibleInteger }
        struct Message: Decodable { let msg: String?; let message: String? }
        let decoder = JSONDecoder()
        try ParsingDiagnostics.validate(data, expecting: .json)
        let code = try decoder.decode(ResponseCode.self, from: data).code.value
        guard code != 0 else { return }
        guard let sendingSMS else { throw Failure.rejected(code) }
        let detail: Message?
        do { detail = try decoder.decode(Message.self, from: data) }
        catch {
            // Keep the original rejection when optional display text is malformed.
            ParsingDiagnostics.recordFallback(error)
            detail = nil
        }
        let reason = [detail?.msg, detail?.message].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { text in
                !text.isEmpty && text.count <= 120 && text.rangeOfCharacter(from: .controlCharacters) == nil
                    && !privateValues.contains { !$0.isEmpty && text.contains($0) }
                    && !text.contains("://") && !text.contains("<") && !text.lowercased().contains("token")
            }
        throw Failure.authentication(code: code, sendingSMS: sendingSMS, reason: reason)
    }
    /// 使用手机号和短信验证码取得生活设备会话凭证。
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
    /// 查询扫码设备的商户信息和可用付款方式。
    /// 新调用请使用 fetchDeviceDetails。
    public func details(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        do { return try await fetchDeviceDetails(device, credential: credential) }
        catch { throw WUSTOperation.utilityRead.outward(error) }
    }

    func detailsCore(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        try await fetchDevice("/ui/app/dev/home/1", device, credential, extra: [])
    }
    /// 读取设备状态快照。未知状态不能作为启动依据。
    /// 新调用请使用 fetchDeviceStatus。
    public func status(_ device: UtilityDevice, credential: UtilityCredential) async throws -> Device {
        do { return try await fetchDeviceStatus(device, credential: credential) }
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
        value.paymentCodes = payload.payItems?.map { $0.type.value } ?? []
        if payload.prepay == false {
            for type in value.paymentCodes {
                if let method = Payment(rawValue: type), !value.payments.contains(method) {
                    value.payments.append(method)
                }
            }
        }
        return value
    }
    /// 复查设备状态和支付方式后提交一次启动请求。成功仅表示请求已受理。
    public func startDispensing(_ device: UtilityDevice, payment: Payment, credential: UtilityCredential) async throws {
        do {
            try await DeviceMutations.shared.performUtilityStart(device, token: credential.token) {
                try await startDispensingCore(device, payment: payment, credential: credential)
            }
        }
        catch { throw WUSTOperation.utilityChange.outward(error) }
    }

    func startDispensingCore(_ device: UtilityDevice, payment: Payment, credential: UtilityCredential) async throws {
        let current: Device
        do { current = try await details(device, credential: credential) }
        catch { throw WUSTOperation.utilityChange.submissionFailure(error, evidence: .notSubmitted) }
        guard current.availability == .idle, current.payments.contains(payment) else {
            throw WUSTOperation.utilityChange.issue(.business(.unavailable), "device")
        }
        try Task.checkCancellation()
        let data = try await request("/dev/start", query: [
            .init(name: "did", value: device.id), .init(name: "upgrade", value: "true"),
            .init(name: "ptype", value: String(payment.rawValue)), .init(name: "rcp", value: "false"),
            .init(name: "cnt", value: "1"), .init(name: "args", value: "")
        ], token: credential.token)
        try checkCode(data)
    }
    /// 发送停止请求。调用后仍应确认现场状态和结算结果。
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
