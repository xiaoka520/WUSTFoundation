import Foundation
import Security

/// 学校当前允许使用的密码找回渠道。
public enum AuthServerPasswordRecoveryMethod: String, Sendable, CaseIterable {
    /// 短信验证码。
    case sms = "cellphone"
    /// 邮箱验证码。
    case email
    /// 企业微信验证码。
    case enterpriseWeChat = "weixinQy"
}

/// 找回密码时的步骤、验证和提交失败原因。
public enum AuthServerPasswordRecoveryError: Error, Sendable, Equatable, LocalizedError {
    /// 找回密码的输入信息无效。
    case invalidInput
    /// 当前步骤已失效，请重新发起密码找回。
    case invalidStep
    /// 上一次密码找回操作尚未结束。
    case operationInProgress
    /// 学校要求进一步核验身份，请在学校页面完成验证。
    case additionalIdentityVerificationRequired
    /// 找回密码请求被拒，保留业务码、可选提示与重发等待秒数。不要记录原始提示。
    case rejected(code: String, message: String?, retryAfterSeconds: Int?)
    /// 学校未接受新密码，可选关联值为本次拒绝提示，请勿直接记录。
    case passwordRejected(message: String?)

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidInput: "找回密码的输入信息无效。"
        case .invalidStep: "当前步骤已失效，请重新发起密码找回。"
        case .operationInProgress: "上一次密码找回操作尚未结束。"
        case .additionalIdentityVerificationRequired: "学校要求进一步核验身份，请在学校页面完成验证。"
        case .rejected: "学校未接受本次密码找回请求。"
        case .passwordRejected: "学校未接受新密码，请检查密码要求。"
        }
    }
}

/// A transaction for one account. The caller collects all CAPTCHA and verification code input.
public actor AuthServerPasswordRecovery {
    /// 当前找回流程的图片验证码，切换账号后请重新获取。
    public struct Captcha: Sendable {
        /// 当前验证图像。
        public let image: Data
        fileprivate let id: String
    }

    private enum Step { case account, verification, password, completed }

    private static let origin = "https://auth.wust.edu.cn"
    private static let encodedService = "https%3A%2F%2Fauth.wust.edu.cn%2FpersonalInfo%2FpersonCenter%2Findex.html"
    /// 服务网站入口。
    public static let website = URL(string: origin + "/retrieve-password/retrievePassword/index.html?service=" + encodedService + "#/")!
    private static let base = URL(string: origin + "/retrieve-password/")!

    private let session: URLSession
    private var step = Step.account
    private var busy = false
    private var captchaID: String?
    private static let initialFields = [
        "accountId": "", "loginNo": "", "cellphone": "", "email": "", "hideCellphone": "",
        "hideEmail": "", "captchaId": "", "captcha": "", "code": "", "type": "cellphone",
        "password": "", "confirmPassword": "", "sign": ""
    ]
    private var fields: [String: Any] = initialFields
    private var methods: [AuthServerPasswordRecoveryMethod] = []
    private var pendingMethod: AuthServerPasswordRecoveryMethod?
    private var publicKey: SecKey?

    /// 使用指定的网络配置开始独立的找回流程，默认使用临时配置。
    public init(sessionConfiguration: URLSessionConfiguration = .ephemeral) {
        let configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
        configuration.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    /// The account step and the SMS step each require their own image.
    public func loadCaptcha() async throws -> Captcha {
        do { return try await loadCaptchaCore() }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    func loadCaptchaCore() async throws -> Captcha {
        guard step == .account || (step == .verification && methods.contains(.sms)) else {
            throw AuthServerPasswordRecoveryError.invalidStep
        }
        try beginOperation()
        defer { busy = false }
        let id = (0..<16).map { _ in String(Int.random(in: 0...9)) }.joined()
        captchaID = nil
        let image = try await request("generateCaptcha", query: [
            URLQueryItem(name: "ltId", value: id), URLQueryItem(name: "codeType", value: "2")
        ])
        guard image.http.mimeType?.hasPrefix("image/") == true, !image.data.isEmpty else {
            throw WUSTOperation.recoverPassword.issue(.business(.invalidImage), "captcha")
        }
        captchaID = id
        return Captcha(image: image.data, id: id)
    }

    /// 确认待找回的账号并取得可用验证方式。后续步骤应使用同一个找回会话。
    public func identifyAccount(
        _ account: String, captcha: Captcha, answer: String
    ) async throws -> [AuthServerPasswordRecoveryMethod] {
        do { return try await identifyAccountCore(account, captcha: captcha, answer: answer) }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    func identifyAccountCore(
        _ account: String, captcha: Captcha, answer: String
    ) async throws -> [AuthServerPasswordRecoveryMethod] {
        guard step == .account else { throw AuthServerPasswordRecoveryError.invalidStep }
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty, account.count <= 30 else { throw AuthServerPasswordRecoveryError.invalidInput }
        try beginOperation()
        defer { busy = false }
        let challenge = try consume(captcha, answer: answer)
        var accountFields = fields.merging(challenge, uniquingKeysWith: { _, new in new })
        accountFields["loginNo"] = account
        let result = try await post("passwordRetrieve/checkUserInfo", accountFields)
        accountFields.merge(try result.requiredFields(), uniquingKeysWith: { _, new in new })
        guard let sign = accountFields["sign"] as? String, !sign.isEmpty else {
            throw WUSTOperation.recoverPassword.badField(accountFields["sign"], "sign", expected: String.self)
        }

        let tenant = try await object("tenant/info", query: [URLQueryItem(name: "type", value: "1")])
        guard let methodList = tenant["retrieveMethod"] as? String else {
            throw WUSTOperation.recoverPassword.badField(tenant["retrieveMethod"], "retrieveMethod", expected: String.self)
        }
        let basic = methodList.split(separator: ",")
        let other = try await post("getRetrieveOtherMethod", ["sign": sign])
        let otherFields = try other.optionalFields()
        if let type = otherFields["type"], !(type is String) {
            throw WUSTOperation.recoverPassword.badField(type, "datas.type", expected: String.self)
        }
        let secondary = (otherFields["type"] as? String ?? "").split(separator: ",")
        methods = [
            basic.contains("1") ? .sms : nil,
            basic.contains("2") ? .email : nil,
            secondary.contains("weixinQy") ? .enterpriseWeChat : nil
        ].compactMap { $0 }
        fields = accountFields
        step = .verification
        return methods
    }

    /// 向账号已绑定的手机申请验证码。需要再次发送时遵守服务端的等待时间。
    @discardableResult
    public func sendSMS(
        to phoneNumber: String, countryCode: String = "+86", captcha: Captcha, answer: String
    ) async throws -> Int {
        do { return try await sendSMSCore(to: phoneNumber, countryCode: countryCode, captcha: captcha, answer: answer) }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    @discardableResult
    func sendSMSCore(
        to phoneNumber: String, countryCode: String = "+86", captcha: Captcha, answer: String
    ) async throws -> Int {
        let country = countryCode.first == "+" ? String(countryCode.dropFirst()) : countryCode
        guard Self.isASCIIDigits(country, max: 3), Self.isASCIIDigits(phoneNumber, max: 15) else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        return try await sendCode(.sms, contact: country + "-" + phoneNumber, captcha: captcha, answer: answer)
    }

    /// The recipient can open the school's link in a browser or pass it to a new recovery transaction.
    /// 申请通过已绑定邮箱接收验证码。调用前先确认该方式可用。
    @discardableResult
    public func sendEmail(to address: String) async throws -> Int {
        do { return try await sendEmailCore(to: address) }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    @discardableResult
    func sendEmailCore(to address: String) async throws -> Int {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }), address.utf8.count <= 245,
              address.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        return try await sendCode(.email, contact: address)
    }

    /// Verifies the link from the school email and returns the account confirmed by the school.
    /// Call on a new transaction, which lets the link be opened after restarting the app.
    public func verifyEmailLink(_ link: URL) async throws -> String {
        do { return try await verifyEmailLinkCore(link) }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    func verifyEmailLinkCore(_ link: URL) async throws -> String {
        guard step == .account else { throw AuthServerPasswordRecoveryError.invalidStep }
        let parameters = try Self.emailLinkParameters(link)
        try beginOperation()
        defer { busy = false }

        var submission = Self.initialFields
        submission["type"] = AuthServerPasswordRecoveryMethod.email.rawValue
        submission["sign"] = parameters.sign
        submission["code"] = parameters.code
        submission["service"] = Self.encodedService
        let result = try await post("passwordRetrieve/resetLink", submission)
        let verified = try result.requiredFields()
        guard let account = verified["loginNo"] as? String, !account.isEmpty else {
            throw WUSTOperation.recoverPassword.badField(verified["loginNo"], "datas.loginNo", expected: String.self)
        }

        fields = (submission as [String: Any]).merging(verified, uniquingKeysWith: { _, new in new })
        captchaID = nil
        step = .password
        return account
    }

    /// 申请通过企业微信接收验证码。不要因收不到回执而自动重复发送。
    @discardableResult
    public func sendEnterpriseWeChatCode() async throws -> Int {
        do { return try await sendEnterpriseWeChatCodeCore() }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    @discardableResult
    func sendEnterpriseWeChatCodeCore() async throws -> Int {
        try await sendCode(.enterpriseWeChat)
    }

    /// 在当前找回流程中验证用户输入的验证码，成功后才能设置新密码。
    public func verifyCode(_ code: String, via method: AuthServerPasswordRecoveryMethod) async throws {
        do { return try await verifyCodeCore(code, via: method) }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    func verifyCodeCore(_ code: String, via method: AuthServerPasswordRecoveryMethod) async throws {
        guard step == .verification, method != .email, method == pendingMethod else {
            throw AuthServerPasswordRecoveryError.invalidStep
        }
        guard !code.isEmpty, code.utf8.count <= 64,
              code.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        try beginOperation()
        defer { busy = false }
        var submission = fields
        submission["code"] = code
        let result = try await post("passwordRetrieve/checkCode", try await encryptContact(in: submission))
        fields = submission.merging(try result.requiredFields(), uniquingKeysWith: { _, new in new })
        pendingMethod = nil
        captchaID = nil
        step = .password
    }

    /// Current school-supplied password requirements, after code verification.
    public func passwordRequirements() async throws -> [String] {
        do { return try await passwordRequirementsCore() }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    func passwordRequirementsCore() async throws -> [String] {
        guard step == .password else { throw AuthServerPasswordRecoveryError.invalidStep }
        try beginOperation()
        defer { busy = false }
        try await checkIdentityRequirement()
        let result = try await post("getAllPwdRules", ["sign": try sign(), "operationSource": 1])
        guard let rules = result.payload as? [String] else { throw WUSTOperation.recoverPassword.badField(result.payload, "passwordRules", expected: [String].self) }
        return rules
    }

    /// 在验证成功后提交新密码与确认值。若无法确认结果，先检查账号状态再继续。
    public func resetPassword(to password: String, confirmation: String) async throws {
        do { return try await resetPasswordCore(to: password, confirmation: confirmation) }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    func resetPasswordCore(to password: String, confirmation: String) async throws {
        guard step == .password else { throw AuthServerPasswordRecoveryError.invalidStep }
        guard !password.isEmpty, password == confirmation, password.utf16.count <= 32,
              password.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        try beginOperation()
        defer { busy = false }
        try await checkIdentityRequirement()
        let ciphertext = try await encrypt(password)
        let score = try await post("common/passwordScoreCheck", [
            "password": ciphertext, "sign": try sign(), "operationSource": 1
        ])
        try Self.checkPasswordScore(score.requiredFields())
        var submission = try await encryptContact(in: fields)
        submission["password"] = ciphertext
        submission["confirmPassword"] = try await encrypt(confirmation)
        _ = try await post("passwordRetrieve/resetPassword", submission)
        fields.removeAll()
        publicKey = nil
        step = .completed
    }

    private func sendCode(
        _ method: AuthServerPasswordRecoveryMethod, contact: String? = nil,
        captcha: Captcha? = nil, answer: String? = nil
    ) async throws -> Int {
        guard step == .verification, methods.contains(method) else {
            throw AuthServerPasswordRecoveryError.invalidStep
        }
        try beginOperation()
        defer { busy = false }

        var outgoing = fields
        outgoing["type"] = method.rawValue
        outgoing["cellphone"] = method == .sms ? contact ?? "" : ""
        outgoing["email"] = method == .email ? contact ?? "" : ""
        outgoing["code"] = ""
        if method == .email {
            // The web app encodes its already percent-encoded service query value.
            outgoing["service"] = Self.encodedService.replacingOccurrences(of: "%", with: "%25")
        } else {
            outgoing.removeValue(forKey: "service")
        }
        let verificationFields = outgoing
        if let captcha, let answer {
            outgoing.merge(try consume(captcha, answer: answer), uniquingKeysWith: { _, new in new })
        }
        let result = try await post("passwordRetrieve/sendCode", try await encryptContact(in: outgoing))
        let receipt = try result.optionalFields()
        fields = verificationFields.merging(receipt, uniquingKeysWith: { _, new in new })
        // Keep the user-entered plaintext only for the subsequent encrypted requests.
        fields["cellphone"] = verificationFields["cellphone"]
        fields["email"] = ""
        pendingMethod = method == .email ? nil : method
        return Response.delay(receipt) ?? 120
    }

    private func beginOperation() throws {
        guard !busy else { throw AuthServerPasswordRecoveryError.operationInProgress }
        try Task.checkCancellation()
        busy = true
    }

    private func consume(_ captcha: Captcha, answer: String) throws -> [String: String] {
        guard captcha.id == captchaID else { throw AuthServerPasswordRecoveryError.invalidStep }
        let answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, answer.utf8.count <= 64 else { throw AuthServerPasswordRecoveryError.invalidInput }
        captchaID = nil
        return ["captcha": answer, "captchaId": captcha.id]
    }

    private func sign() throws -> String {
        guard let sign = fields["sign"] as? String, !sign.isEmpty else {
            throw WUSTOperation.recoverPassword.badField(fields["sign"], "sign", expected: String.self)
        }
        return sign
    }

    private func checkIdentityRequirement() async throws {
        let data = try await object("realPersonAuth/getRealPersonEnable", query: [
            URLQueryItem(name: "authScenes", value: "1")
        ])
        let result = try Response(data)
        guard let number = result.payload as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw WUSTOperation.recoverPassword.badField(result.payload, "datas", expected: Bool.self)
        }
        let required = number.boolValue
        if required { throw AuthServerPasswordRecoveryError.additionalIdentityVerificationRequired }
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> Response {
        try await Response(object(path, body: body))
    }

    private func object(
        _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil
    ) async throws -> [String: Any] {
        let response = try await request(path, query: query, body: body)
        return try WUSTOperation.recoverPassword.object(response.data)
    }

    private func request(
        _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil
    ) async throws -> HTTPResponse {
        var url = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        url.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(Self.website.absoluteString.components(separatedBy: "#")[0], forHTTPHeaderField: "Referer")
        if let body {
            request.httpMethod = "POST"
            request.setValue(Self.origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let response = try await HTTPTransport().send(
            request, using: session, redirect: .sameResource, maximumResponseBytes: 1_000_000
        )
        try response.validate(requestedURL: request.url!)
        try ParsingDiagnostics.inspectPage(response.data)
        return response
    }

    private func encryptContact(in fields: [String: Any]) async throws -> [String: Any] {
        var encrypted = fields
        for key in ["cellphone", "email"] {
            if let value = fields[key] as? String, !value.isEmpty {
                encrypted[key] = try await encrypt(value)
            }
        }
        return encrypted
    }

    private func encrypt(_ plaintext: String) async throws -> String {
        let key: SecKey
        if let publicKey {
            key = publicKey
        } else {
            let value = try await object("getPublicKey", query: [
                URLQueryItem(name: "n", value: String(Int64(Date().timeIntervalSince1970 * 1000)))
            ])
            guard let encoded = value["publicKey"] as? String else {
                throw WUSTOperation.recoverPassword.badField(value["publicKey"], "publicKey", expected: String.self)
            }
            key = try Self.parsePublicKey(encoded)
            publicKey = key
        }
        let data = Data(plaintext.utf8)
        guard data.count <= SecKeyGetBlockSize(key) - 11 else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, nil) else {
            throw WUSTOperation.recoverPassword.issue(.format, "contact")
        }
        return (encrypted as Data).base64EncodedString()
    }

    private static func isASCIIDigits(_ value: String, max: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= max && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}

private extension AuthServerPasswordRecovery {
    static func emailLinkParameters(_ link: URL) throws -> (sign: String, code: String) {
        guard link.scheme == "https", link.host == website.host, link.port == nil || link.port == 443,
              link.user == nil, link.password == nil, link.path == website.path,
              let fragment = URLComponents(url: link, resolvingAgainstBaseURL: false)?.percentEncodedFragment,
              fragment.hasPrefix("/?"),
              let items = URLComponents(string: fragment)?.queryItems else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        let parts = Dictionary(grouping: items, by: \.name)
        guard parts["type"]?.count == 1, parts["type"]?.first?.value == AuthServerPasswordRecoveryMethod.email.rawValue,
              parts["sign"]?.count == 1, let sign = parts["sign"]?.first?.value, !sign.isEmpty,
              parts["code"]?.count == 1, let code = parts["code"]?.first?.value, !code.isEmpty else {
            throw AuthServerPasswordRecoveryError.invalidInput
        }
        return (sign, code)
    }

    struct Response {
        let payload: Any?

        // Timing metadata is advisory. A malformed value must not undo a successful send.
        static func delay(_ fields: [String: Any]) -> Int? {
            guard let value = fields["limitTime"] else { return nil }
            guard let delay = integer(value), (0...86400).contains(delay) else {
                _ = invalidInteger(value, "datas.limitTime")
                return nil
            }
            return delay
        }

        static func invalidInteger(_ value: Any?, _ path: StaticString) -> WUSTFailure {
            if value is String { return WUSTOperation.recoverPassword.issue(.format, path) }
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                return WUSTOperation.recoverPassword.issue(.type, path)
            }
            return WUSTOperation.recoverPassword.badField(value, path, expected: NSNumber.self)
        }

        init(_ value: [String: Any]) throws {
            guard let code = value["code"] as? String ?? Self.integer(value["code"]).map(String.init),
                  !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Self.invalidInteger(value["code"], "code")
            }
            payload = value["datas"]
            guard code == "0" else {
                // Never replace a business rejection with an error decoding optional retry metadata.
                let delay: Int?
                do { delay = Self.delay(try optionalFields()) }
                catch is WUSTFailure { delay = nil }
                throw AuthServerPasswordRecoveryError.rejected(
                    code: code, message: value["message"] as? String, retryAfterSeconds: delay
                )
            }
        }

        func optionalFields() throws -> [String: Any] {
            if payload == nil || payload is NSNull { return [:] }
            return try objectFields()
        }

        private func objectFields() throws -> [String: Any] {
            if let fields = payload as? [String: Any] { return fields }
            if let string = payload as? String {
                let object: Any
                do { object = try JSONSerialization.jsonObject(with: Data(string.utf8), options: .fragmentsAllowed) }
                catch { throw WUSTOperation.recoverPassword.issue(.format, "datas") }
                guard let fields = object as? [String: Any] else {
                    throw WUSTOperation.recoverPassword.badField(object, "datas", expected: [String: Any].self)
                }
                return fields
            }
            throw WUSTOperation.recoverPassword.badField(payload, "datas", expected: [String: Any].self)
        }

        func requiredFields() throws -> [String: Any] {
            let fields = try objectFields()
            guard !fields.isEmpty else { throw WUSTOperation.recoverPassword.issue(.format, "datas") }
            return fields
        }

        static func integer(_ value: Any?) -> Int? {
            JSONScalar.integer(value)
        }
    }

    static func checkPasswordScore(_ fields: [String: Any]) throws {
        func number(_ key: StaticString) throws -> Int {
            let raw = fields[key.description]
            guard let value = Response.integer(raw) else {
                throw Response.invalidInteger(raw, key)
            }
            return value
        }

        let passes: Bool
        switch try number("pwdRule") {
        case 1:
            passes = try number("score") >= number("minScore")
        case 2:
            passes = try number("pwdKind") >= number("confPwdKind") && number("pwdLength") >= number("confPwdLength")
        case 3:
            let provided = try WUSTOperation.recoverPassword.required(fields, "pwdMatchTypes", as: String.self)
            let required = try WUSTOperation.recoverPassword.required(fields, "confPwdMatchTypes", as: String.self)
            passes = try number("pwdLength") >= number("confPwdLength")
                && Set(required.split(separator: ",")).isSubset(of: Set(provided.split(separator: ",")))
        default:
            throw WUSTOperation.recoverPassword.issue(.inconsistent, "pwdRule")
        }
        let message = fields["message"] as? String
        guard passes, message?.isEmpty != false else {
            throw AuthServerPasswordRecoveryError.passwordRejected(message: message)
        }
    }

    static func parsePublicKey(_ encoded: String) throws -> SecKey {
        guard let bytes = Data(base64Encoded: encoded),
              let key = rsaKeyBytes(bytes),
              let publicKey = SecKeyCreateWithData(key as CFData, [
                kSecAttrKeyType: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass: kSecAttrKeyClassPublic
              ] as CFDictionary, nil) else {
            throw WUSTOperation.recoverPassword.issue(.format, "publicKey")
        }
        return publicKey
    }

    /// The endpoint sends DER SubjectPublicKeyInfo. Security imports its embedded PKCS#1 key.
    static func rsaKeyBytes(_ data: Data) -> Data? {
        func read(_ tag: UInt8, at cursor: inout Int) -> Range<Int>? {
            guard cursor + 2 <= data.count, data[cursor] == tag else { return nil }
            let first = Int(data[cursor + 1])
            cursor += 2
            var length = first
            if first >= 128 {
                let count = first - 128
                guard (1...3).contains(count), cursor + count <= data.count else { return nil }
                length = 0
                for _ in 0..<count {
                    length = length * 256 + Int(data[cursor])
                    cursor += 1
                }
            }
            guard length <= data.count - cursor else { return nil }
            let range = cursor..<(cursor + length)
            cursor = range.upperBound
            return range
        }

        var cursor = 0
        guard let sequence = read(0x30, at: &cursor), cursor == data.count else { return nil }
        cursor = sequence.lowerBound
        let rsaIdentifier = Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
        guard let algorithm = read(0x30, at: &cursor), data[algorithm] == rsaIdentifier,
              let bits = read(0x03, at: &cursor), cursor == sequence.upperBound,
              bits.count > 1, data[bits.lowerBound] == 0 else { return nil }
        return Data(data[(bits.lowerBound + 1)..<bits.upperBound])
    }
}
