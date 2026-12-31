import Foundation
import Security

public enum AuthServerPasswordRecoveryMethod: String, Sendable, CaseIterable {
    case sms = "cellphone"
    case email
    case enterpriseWeChat = "weixinQy"
}

public enum AuthServerPasswordRecoveryError: Error, Sendable, Equatable, LocalizedError {
    case invalidInput
    case invalidStep
    case operationInProgress
    case additionalIdentityVerificationRequired
    case rejected(code: String, message: String?, retryAfterSeconds: Int?)
    case passwordRejected(message: String?)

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
    public struct Captcha: Sendable {
        public let image: Data
        fileprivate let id: String
    }

    private enum Step { case account, verification, password, completed }

    private static let origin = "https://auth.wust.edu.cn"
    private static let encodedService = "https%3A%2F%2Fauth.wust.edu.cn%2FpersonalInfo%2FpersonCenter%2Findex.html"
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
        let secondary = (other.fields["type"] as? String ?? "").split(separator: ",")
        methods = [
            basic.contains("1") ? .sms : nil,
            basic.contains("2") ? .email : nil,
            secondary.contains("weixinQy") ? .enterpriseWeChat : nil
        ].compactMap { $0 }
        fields = accountFields
        step = .verification
        return methods
    }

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
        guard let account = result.fields["loginNo"] as? String, !account.isEmpty else {
            throw WUSTOperation.recoverPassword.badField(result.fields["loginNo"], "loginNo", expected: String.self)
        }

        fields = (submission as [String: Any]).merging(result.fields, uniquingKeysWith: { _, new in new })
        captchaID = nil
        step = .password
        return account
    }

    @discardableResult
    public func sendEnterpriseWeChatCode() async throws -> Int {
        do { return try await sendEnterpriseWeChatCodeCore() }
        catch { throw WUSTOperation.recoverPassword.outward(error) }
    }

    @discardableResult
    func sendEnterpriseWeChatCodeCore() async throws -> Int {
        try await sendCode(.enterpriseWeChat)
    }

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
        fields = submission.merging(result.fields, uniquingKeysWith: { _, new in new })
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
        try Self.checkPasswordScore(score.fields)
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
        fields = verificationFields.merging(result.fields, uniquingKeysWith: { _, new in new })
        // Keep the user-entered plaintext only for the subsequent encrypted requests.
        fields["cellphone"] = verificationFields["cellphone"]
        fields["email"] = ""
        pendingMethod = method == .email ? nil : method
        return result.retryAfterSeconds ?? 120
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
        let fields: [String: Any]

        var retryAfterSeconds: Int? {
            Self.integer(fields["limitTime"]).flatMap { $0 >= 0 ? $0 : nil }
        }

        init(_ value: [String: Any]) throws {
            guard let code = value["code"] as? String ?? Self.integer(value["code"]).map(String.init) else {
                throw WUSTOperation.recoverPassword.badField(value["code"], "code", expected: Int.self)
            }
            payload = value["datas"]
            if let string = payload as? String, let data = string.data(using: .utf8) {
                if code == "0", ParsingDiagnostics.shape(data) == .json {
                    fields = try WUSTOperation.recoverPassword.object(data)
                } else {
                    fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                }
            } else {
                fields = payload as? [String: Any] ?? [:]
            }
            guard code == "0" else {
                throw AuthServerPasswordRecoveryError.rejected(
                    code: code, message: value["message"] as? String, retryAfterSeconds: retryAfterSeconds
                )
            }
        }

        func requiredFields() throws -> [String: Any] {
            guard !fields.isEmpty else {
                if payload is String { throw WUSTOperation.recoverPassword.issue(.format, "datas") }
                throw WUSTOperation.recoverPassword.badField(payload, "datas", expected: [String: Any].self)
            }
            return fields
        }

        static func integer(_ value: Any?) -> Int? {
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return value as? Int ?? (value as? String).flatMap(Int.init)
        }
    }

    static func checkPasswordScore(_ fields: [String: Any]) throws {
        func number(_ key: String) throws -> Int {
            guard let value = Response.integer(fields[key]) else {
                throw WUSTOperation.recoverPassword.issue(.type, "passwordScore")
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
            guard let provided = fields["pwdMatchTypes"] as? String,
                  let required = fields["confPwdMatchTypes"] as? String else {
                throw WUSTOperation.recoverPassword.issue(.type, "pwdMatchTypes")
            }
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
