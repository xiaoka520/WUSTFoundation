import CoreFoundation
import Foundation

/// Drives the school's personal-center registration API without a WebView. The originating
/// client owns login recovery; this object owns a separate cookie session and one registration.
public actor AuthServerPasskeyRegistration {
    private static let page = URL(string: "https://auth.wust.edu.cn/personalInfo/personCenter/index.html")!
    private let session: URLSession
    private let deviceName: String
    private let userAgent: String
    private let allowsRegistration: Bool
    private let validateOwner: @Sendable () async throws -> Void
    private let otpCode: @Sendable (Date) async throws -> String?
    private var prepared = false
    private var verificationSatisfied = false
    private var lastRequestPath: String?
    private var lastRejectionReason: String?
    private var removalTarget: (user: String, device: String, owner: String)?
    private var removed = false
    private var cancelled = false
    private var cancelOperation: (@Sendable () -> Void)?
    private var challenge: PasskeyRegistrationChallenge?
    private var automaticOTPAttempted = false
    private var completed: PasskeyRegistrationResult?
    private var uncertain = false

    init(deviceName: String, applicationName: String? = nil, allowsRegistration: Bool = true, session: URLSession,
         validateOwner: @escaping @Sendable () async throws -> Void,
         otpCode: @escaping @Sendable (Date) async throws -> String?) throws {
        // `deviceName` is accepted for API compatibility but no longer shown: the school's
        // device list truncates long names, so the name is exactly the client label
        // ("FiveEggs K7M2QX"), which also matches the UA suffix.
        let identity = try PasskeyApplicationIdentity(applicationName: applicationName)
        self.userAgent = identity.userAgent
        self.allowsRegistration = allowsRegistration
        self.deviceName = identity.sourceIdentifier
        self.session = session
        self.validateOwner = validateOwner
        self.otpCode = otpCode
    }

    deinit { session.invalidateAndCancel() }

    /// 仍等待用户完成的验证挑战。
    public var pendingChallenge: PasskeyRegistrationChallenge? { challenge }
    /// The label this flow will register under, e.g. "FiveEggs K7M2QX".
    public var label: String { deviceName }

    /// Automatically attempts a confirmed local TOTP once, only when the personal center
    /// actually offers OTP. SMS/email are sent only through sendVerificationCode().
    /// The callback normally calls LocalPasskeyAuthenticator.create(optionsJSON:).
    public func register(
        createCredential: @escaping @Sendable (Data) async throws -> Data,
        discardCredential: @escaping @Sendable (Data) async -> Void = { _ in }
    ) async throws -> PasskeyRegistrationOutcome {
        do { return try await registerCore(createCredential: createCredential, discardCredential: discardCredential) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func registerCore(
        createCredential: @escaping @Sendable (Data) async throws -> Data,
        discardCredential: @escaping @Sendable (Data) async -> Void = { _ in }
    ) async throws -> PasskeyRegistrationOutcome {
        try await perform {
            try await self.performRegistration(createCredential: createCredential, discardCredential: discardCredential)
        }
    }

    #if canImport(Security) && canImport(LocalAuthentication)
    /// Keeps system user verification as the authenticator's default, and removes a local
    /// candidate only when it is certain the school has not accepted it.
    public func register(using authenticator: LocalPasskeyAuthenticator) async throws -> PasskeyRegistrationOutcome {
        do { return try await registerCore(using: authenticator) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func registerCore(using authenticator: LocalPasskeyAuthenticator) async throws -> PasskeyRegistrationOutcome {
        try await register(createCredential: { options in
            try await authenticator.create(optionsJSON: options)
        }, discardCredential: { id in
            do { try await authenticator.removeCredential(id: id) } catch { ParsingDiagnostics.recordFallback(WUSTFailureReason.saveFailed) }
        })
    }
    #endif

    /// 在注册会话中申请验证代码。仅选择本次注册返回的可用渠道。
    public func sendVerificationCode(
        method: PasskeyRegistrationVerificationMethod, challengeID: UUID
    ) async throws -> PasskeyRegistrationCodeReceipt {
        do { return try await sendVerificationCodeCore(method: method, challengeID: challengeID) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func sendVerificationCodeCore(
        method: PasskeyRegistrationVerificationMethod, challengeID: UUID
    ) async throws -> PasskeyRegistrationCodeReceipt {
        try await perform { try await self.performSendCode(method: method, challengeID: challengeID) }
    }

    /// Completes this object's personal-center challenge. Call register() again afterward;
    /// it fetches a fresh registration challenge and completes the remaining steps.
    public func submitVerification(
        method: PasskeyRegistrationVerificationMethod, code: String, password: String? = nil, challengeID: UUID
    ) async throws {
        do { return try await submitVerificationCore(method: method, code: code, password: password, challengeID: challengeID) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func submitVerificationCore(
        method: PasskeyRegistrationVerificationMethod, code: String, password: String? = nil, challengeID: UUID
    ) async throws {
        try await perform {
            try await self.requireChallenge(challengeID, method: method)
            try await self.verify(method: method, code: code, password: password)
            await self.clearChallenge()
        }
    }

    /// Password verification requires the school's image CAPTCHA. No CAPTCHA is solved here.
    public func fetchPasswordCaptcha(challengeID: UUID) async throws -> Data {
        do { return try await fetchPasswordCaptchaCore(challengeID: challengeID) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func fetchPasswordCaptchaCore(challengeID: UUID) async throws -> Data {
        try await perform {
            try await self.requireChallenge(challengeID, method: .password)
            return try await self.load(path: "/captcha/checkCode", method: "GET", image: true)
        }
    }

    /// 取消当前注册流程。重新注册时请先取得新的验证状态。
    public func cancel() {
        cancelled = true
        cancelOperation?()
        session.invalidateAndCancel()
        challenge = nil
    }

    private func perform<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
        guard !cancelled else { throw CancellationError() }
        guard cancelOperation == nil else { throw PasskeyRegistrationError.operationInProgress }
        let task = Task { try await body() }
        cancelOperation = { task.cancel() }
        defer { cancelOperation = nil }
        do {
            return try await withTaskCancellationHandler {
                let value = try await task.value
                try await checkActive()
                return value
            } onCancel: { task.cancel() }
        } catch PasskeyRegistrationError.rejected(let code) {
            throw PasskeyRegistrationError.requestRejected(endpoint: lastRequestPath ?? "unknown", code: code, reason: lastRejectionReason)
        }
    }

    private func checkActive() async throws {
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        try await validateOwner()
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
    }

    private func performRegistration(
        createCredential: @Sendable (Data) async throws -> Data,
        discardCredential: @Sendable (Data) async -> Void
    ) async throws -> PasskeyRegistrationOutcome {
        try await checkActive()
        guard allowsRegistration else { throw PasskeyRegistrationError.invalidOperation }
        if let completed { return .registered(completed) }
        guard !uncertain else { throw PasskeyRegistrationError.completionUncertain }
        if let challenge = try await prepareVerification() { return .verificationRequired(challenge) }

        let start = try await json(path: "/accountSecurity/startRegister")
        try Self.requireSuccess(start)
        let request = try WUSTOperation.registerPasskey.required(start, "datas.request", as: [String: Any].self)
        guard let requestID = Self.identifier(request["requestId"]) else {
            throw WUSTOperation.registerPasskey.badField(request["requestId"], "datas.request.requestId", expected: String.self)
        }
        let options = try WUSTOperation.registerPasskey.required(start, "datas.request.publicKeyCredentialCreationOptions", as: [String: Any].self)
        let optionsJSON = try JSONSerialization.data(withJSONObject: options)
        // Reject foreign origins/RPs before asking the host to create a hardware key.
        try Self.validateCreationOptions(options)
        let token = try Self.optionalIdentifier(request["sessionToken"])
        try await checkActive()
        let credentialJSON = try await createCredential(optionsJSON)
        let credentialID = try Self.credentialID(in: credentialJSON)
        var mayHaveReachedSchool = false
        do {
            try await checkActive()
            let credential = try Self.validateCredential(credentialJSON, options: options)
            let envelope: [String: Any] = ["requestId": requestID, "credential": credential,
                "sessionToken": token as Any? ?? NSNull()]
            let response = String(decoding: try JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
            // As on the official page, a new device passes null for anonbiometricsd. This
            // deliberately never replaces a previously registered device's credential.
            try await checkActive()
            mayHaveReachedSchool = true
            let finish = try await json(path: "/accountSecurity/finishRegister", fields: [
                "deviceName": deviceName, "anonbiometricsd": NSNull(), "response": response])
            if try Self.businessCode(finish) != "0" {
                mayHaveReachedSchool = false
                try Self.requireSuccess(finish)
            }
            let op = WUSTOperation.registerPasskey
            guard let data = finish["datas"] as? [String: Any] else {
                throw op.badField(finish["datas"], "datas", expected: [String: Any].self)
            }
            guard let userID = Self.identifier(data["result"]) else {
                throw op.badField(data["result"], "datas.result", expected: String.self)
            }
            guard let deviceID = Self.identifier(data["anonbiometricsd"]) else {
                throw op.badField(data["anonbiometricsd"], "datas.anonbiometricsd", expected: String.self)
            }
            let result = PasskeyRegistrationResult(binding: AuthServerPasskeyBinding(userID: userID, deviceID: deviceID),
                credentialID: credentialID, label: deviceName)
            completed = result
            return .registered(result)
        } catch {
            if let failure = error as? PasskeyRegistrationError, failure == .authenticationRequired {
                mayHaveReachedSchool = false
            }
            if mayHaveReachedSchool {
                uncertain = true
                if let failure = error as? WUSTFailure {
                    // The parser already reported the precise cause. Keep its location without suggesting a replay.
                    throw WUSTFailure(operation: .registerPasskey, reason: .business(.unconfirmed),
                                      diagnosticID: failure.diagnosticID, fieldPath: failure.fieldPath)
                }
                throw PasskeyRegistrationError.completionUncertain
            }
            await discardCredential(credentialID)
            throw error
        }
    }

    /// Read-only check of a saved binding. Does not recheck identity, send a code, enroll,
    /// or delete a device. Useful for confirming the personal-center session before removal.
    public func isRegistered(binding: AuthServerPasskeyBinding) async throws -> Bool {
        do { return try await isRegisteredCore(binding: binding) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func isRegisteredCore(binding: AuthServerPasskeyBinding) async throws -> Bool {
        try await perform { try await self.inspectBinding(binding) }
    }

    private func inspectBinding(_ binding: AuthServerPasskeyBinding) async throws -> Bool {
        guard !binding.deviceID.isEmpty, binding.deviceID.utf8.count <= 16384 else {
            throw PasskeyRegistrationError.invalidInput
        }
        try await preparePage()
        do { _ = try await deviceOwner(deviceID: binding.deviceID); return true }
        catch PasskeyRegistrationError.deviceNotFound { return false }
    }

    /// Deletes exactly the saved school binding. No UA-based matching or bulk deletion.
    /// Keep local keys until this returns removed; an interrupted response is not success.
    public func remove(binding: AuthServerPasskeyBinding) async throws -> PasskeyRemovalOutcome {
        do { return try await removeCore(binding: binding) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func removeCore(binding: AuthServerPasskeyBinding) async throws -> PasskeyRemovalOutcome {
        try await perform { try await self.performRemoval(binding: binding) }
    }

    private func performRemoval(binding: AuthServerPasskeyBinding) async throws -> PasskeyRemovalOutcome {
        guard !binding.userID.isEmpty, binding.userID.utf8.count <= 16384,
              !binding.deviceID.isEmpty, binding.deviceID.utf8.count <= 16384 else {
            throw PasskeyRegistrationError.invalidInput
        }
        try await checkActive()
        if let target = removalTarget {
            guard target.user == binding.userID, target.device == binding.deviceID else {
                throw PasskeyRegistrationError.invalidInput
            }
        } else {
            try await preparePage()
            do {
                let owner = try await deviceOwner(deviceID: binding.deviceID)
                removalTarget = (binding.userID, binding.deviceID, owner)
            } catch PasskeyRegistrationError.deviceNotFound {
                // An authoritative complete list confirms the credential was already revoked,
                // for example on the school's web page. Allow the app to finish local cleanup.
                removalTarget = (binding.userID, binding.deviceID, "")
                removed = true
                return .removed
            }
        }
        if removed { return .removed }
        if let challenge = try await prepareVerification() { return .verificationRequired(challenge) }
        guard let owner = removalTarget?.owner else { throw WUSTOperation.registerPasskey.issue(.missing, "owner") }
        let response = try await self.json(path: "/accountSecurity/deleteDevice",
            fields: ["id": binding.deviceID, "response": owner])
        try Self.requireSuccess(response)
        removed = true
        return .removed
    }

    private func deviceOwner(deviceID: String) async throws -> String {
        for page in 1...20 {
            let result = try await json(path: "/accountSecurity/queryAllDevices",
                                        fields: ["pageNumber": page, "pageSize": 10])
            try Self.requireSuccess(result)
            guard let rows = result["datas"] as? [[String: Any]] else {
                throw WUSTOperation.registerPasskey.badField(result["datas"], "datas", expected: [[String: Any]].self)
            }
            // An unreadable row cannot prove that the local credential was revoked remotely.
            let matches = try rows.filter { row in
                guard let id = Self.identifier(row["id"]) else {
                    throw WUSTOperation.registerPasskey.badField(row["id"], "datas.id", expected: String.self)
                }
                return id == deviceID
            }
            guard matches.count <= 1 else { throw WUSTOperation.registerPasskey.issue(.inconsistent, "devices") }
            if let row = matches.first {
                guard let owner = Self.identifier(row["userId"]) else { throw WUSTOperation.registerPasskey.badField(row["userId"], "datas.userId", expected: String.self) }
                return owner
            }
            if rows.count < 10 { throw PasskeyRegistrationError.deviceNotFound }
        }
        // Reaching a pagination cap is not proof of absence.
        throw PasskeyRegistrationError.devicePageLimitExceeded
    }

    private func preparePage() async throws {
        if !prepared {
            try await prepareBrowserIdentity()
            _ = try await load(path: nil, method: "GET")
            // The official SPA route guard performs this before entering account security.
            let configuration = try await json(path: "/common/getUserConf")
            try Self.requireSuccess(configuration)
            prepared = true
        }
    }

    private func prepareBrowserIdentity() async throws {
        try await checkActive()
        let endpoint = URL(string: "https://auth.wust.edu.cn/authserver/bfp/info")!
        let storage = session.configuration.httpCookieStorage
        if storage?.cookies(for: endpoint)?.contains(where: {
            $0.name == "MULTIFACTOR_BROWSER_FINGERPRINT" && !$0.value.isEmpty
        }) == true { return }
        // Match common-header.js's setBFP handshake. Use an opaque random app identity,
        // never browser canvas data or a copied Safari fingerprint.
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "bfp", value: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://auth.wust.edu.cn/authserver/login", forHTTPHeaderField: "Referer")
        lastRequestPath = "/authserver/bfp/info"
        let (data, http) = try await loadResponse(request, limit: 1_000_000) { http in
            if http.statusCode == 401 { throw PasskeyRegistrationError.authenticationRequired }
            guard http.url?.host == endpoint.host, http.url?.path == endpoint.path, !(300..<400).contains(http.statusCode)
            else { throw PasskeyRegistrationError.unexpectedRedirect }
            guard http.statusCode == 200 else { throw PasskeyRegistrationError.unexpectedStatusCode(http.statusCode) }
        }
        if !data.isEmpty {
            let object = try WUSTOperation.registerPasskey.object(data)
            if object["code"] != nil { try Self.requireSuccess(object) }
        }
        // Unlike other endpoints, this handshake has an empty response body. Its output
        // is Set-Cookie, which is installed in this flow's isolated URLSession cookie jar.
        if let fields = http.allHeaderFields as? [String: String], let url = http.url {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
                storage?.setCookie(cookie)
            }
        }
        guard storage?.cookies(for: endpoint)?.contains(where: {
            $0.name == "MULTIFACTOR_BROWSER_FINGERPRINT" && !$0.value.isEmpty
        }) == true else { throw PasskeyRegistrationError.browserIdentityUnavailable }
    }

    private func prepareVerification() async throws -> PasskeyRegistrationChallenge? {
        try await checkActive()
        if verificationSatisfied { return nil }
        if let challenge { return challenge }
        try await preparePage()
        let necessity = try await json(path: "/common/isUserRecheckNecessary", method: "GET")
        let necessityCode = try Self.businessCode(necessity)
        if necessityCode == "2106010002" {
            let pending = try await makeChallenge()
            challenge = pending
            if pending.methods.contains(.otp), !automaticOTPAttempted {
                automaticOTPAttempted = true
                let code: String?
                do {
                    let now = try await referenceDate()
                    code = try await otpCode(now)
                }
                catch is CancellationError { throw CancellationError() }
                catch PasskeyRegistrationError.authenticationRequired { throw PasskeyRegistrationError.authenticationRequired }
                catch {
                    try Task.checkCancellation()
                    ParsingDiagnostics.recordFallback(error)
                    return pending
                }
                if let code {
                    do {
                        try await verify(method: .otp, code: code, password: nil)
                        challenge = nil
                    } catch PasskeyRegistrationError.rejected {
                        let rejected = PasskeyRegistrationChallenge(id: pending.id, methods: pending.methods,
                            unsupportedMethods: pending.unsupportedMethods, maskedPhone: pending.maskedPhone,
                            maskedEmail: pending.maskedEmail, automaticOTPRejected: true)
                        challenge = rejected
                        return rejected
                    }
                }
            }
            if let challenge { return challenge }
        } else {
            try Self.requireSuccess(necessity)
            verificationSatisfied = true
        }

        return nil
    }

    private func makeChallenge() async throws -> PasskeyRegistrationChallenge {
        let response = try await json(path: "/common/recheckApproach")
        try Self.requireSuccess(response)
        let raw = try WUSTOperation.registerPasskey.required(response, "datas.approachName", as: String.self)
        guard raw.utf8.count <= 512 else { throw WUSTOperation.registerPasskey.issue(.format, "datas.approachName") }
        let names = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { throw WUSTOperation.registerPasskey.issue(.format, "datas.approachName") }
        var methods: [PasskeyRegistrationVerificationMethod] = []
        for name in names {
            if let method = PasskeyRegistrationVerificationMethod(rawValue: name), !methods.contains(method) { methods.append(method) }
        }
        var phone: String?, email: String?
        if methods.contains(.phone) || methods.contains(.email) {
            let account = try await json(path: "/accountSecurity/accountSetting")
            try Self.requireSuccess(account)
            let fields = account["datas"] as? [String: Any]
            phone = Self.mask(fields?["telephoneNumber"] as? String, email: false)
            email = Self.mask(fields?["securityEmail"] as? String, email: true)
        }
        return PasskeyRegistrationChallenge(id: UUID(), methods: methods,
            unsupportedMethods: names.filter { PasskeyRegistrationVerificationMethod(rawValue: $0) == nil }.map(Self.safeCode),
            maskedPhone: phone, maskedEmail: email, automaticOTPRejected: false)
    }

    private func requireChallenge(_ id: UUID, method: PasskeyRegistrationVerificationMethod) throws {
        guard let challenge else { throw PasskeyRegistrationError.verificationNotPending }
        guard challenge.id == id else { throw PasskeyRegistrationError.staleChallenge }
        guard challenge.methods.contains(method) else { throw PasskeyRegistrationError.unsupportedMethod }
    }

    private func clearChallenge() { challenge = nil }

    private func performSendCode(method: PasskeyRegistrationVerificationMethod, challengeID: UUID) async throws -> PasskeyRegistrationCodeReceipt {
        try requireChallenge(challengeID, method: method)
        guard method == .phone || method == .email else { throw PasskeyRegistrationError.unsupportedMethod }
        let signResponse = try await json(path: "/common/getSign", fields: ["type": method == .phone ? "1" : "2"])
        try Self.requireSuccess(signResponse)
        guard let sign = Self.identifier(signResponse["datas"]) else {
            throw WUSTOperation.registerPasskey.badField(signResponse["datas"], "datas", expected: String.self)
        }
        let response = try await json(path: method == .phone ? "/common/sendReAuthPhoneDynamicCode" : "/common/sendReauthEmailCode", fields: ["sign": sign])
        try Self.requireSuccess(response)
        let raw = Self.scalarString(response["datas"])
        let interval = raw.flatMap(Int.init).flatMap { (0...86400).contains($0) ? $0 : nil }
        return PasskeyRegistrationCodeReceipt(resendAfterSeconds: interval)
    }

    private func verify(method: PasskeyRegistrationVerificationMethod, code: String, password: String?) async throws {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 128 else { throw PasskeyRegistrationError.invalidInput }
        var fields = ["reauthType": method.rawValue, "captcha": value]
        if method == .password {
            guard let password, !password.isEmpty, password.utf8.count <= 4096,
                  let key = session.configuration.httpCookieStorage?.cookies(for: Self.page)?.first(where: { $0.name == "WIS_PER_ENC" })?.value,
                  [16, 24, 32].contains(key.utf8.count) else { throw PasskeyRegistrationError.invalidInput }
            fields["password"] = try AuthServerEncryption.encrypt(Data(password.utf8), key: key)
        }
        let response = try await json(path: "/common/recheckUserInfo", fields: fields)
        try Self.requireSuccess(response)
        verificationSatisfied = true
    }

    private func referenceDate() async throws -> Date {
        let started = Date()
        let response = try await json(path: "/systemTime", method: "GET")
        try Self.requireSuccess(response)
        guard let date = AuthServerReAuthService.parseServerTime(response["systemTime"] as? String, now: started) else {
            throw WUSTOperation.registerPasskey.badField(response["systemTime"], "systemTime", expected: String.self)
        }
        return date
    }

    private func json(path: String, method: String = "POST", fields: [String: Any] = [:]) async throws -> [String: Any] {
        let data = try await load(path: path, method: method, fields: fields)
        let object = try WUSTOperation.registerPasskey.object(data)
        lastRejectionReason = Self.safeReason(object["message"] as? String, fields: fields)
        return object
    }

    private static func safeReason(_ raw: String?, fields: [String: Any]) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var text = String(raw.prefix(240)).replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        for key in ["captcha", "password", "sign", "response", "id", "anonbiometricsd"] {
            if let value = fields[key] as? String, !value.isEmpty { text = text.replacingOccurrences(of: value, with: "[已隐藏]") }
        }
        text = text.replacingOccurrences(of: #"https?://[^\s]+|[A-Za-z0-9_@+/=%:.?&-]{4,}"#, with: "[已隐藏]", options: .regularExpression)
            .components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(160))
    }

    private func load(path: String?, method: String, fields: [String: Any] = [:], image: Bool = false) async throws -> Data {
        try await checkActive()
        var components = URLComponents(url: path.map { URL(string: "https://auth.wust.edu.cn/personalInfo" + $0)! } ?? Self.page,
            resolvingAgainstBaseURL: false)!
        if path != nil && method == "GET" {
            components.queryItems = [URLQueryItem(name: image ? "data" : "t",
                value: String(Int(Date().timeIntervalSince1970 * (image ? 1000 : 1))))]
        }
        let url = components.url!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.page.absoluteString, forHTTPHeaderField: "Referer")
        if path != nil {
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            request.setValue(image ? "image/*" : "application/json", forHTTPHeaderField: "Accept")
            let cookies = session.configuration.httpCookieStorage?.cookies(for: url) ?? []
            for (cookie, header) in [("REFERERCE_TOKEN", "refererToken"), ("XSRF-TOKEN", "X-XSRF-TOKEN")] {
                if let value = cookies.first(where: { $0.name == cookie })?.value {
                    request.setValue(cookie == "XSRF-TOKEN" ? value.removingPercentEncoding ?? value : value, forHTTPHeaderField: header)
                }
            }
        }
        if method == "POST" {
            request.setValue("https://auth.wust.edu.cn", forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var fields = fields
            fields["n"] = String(Double.random(in: 0..<1))
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        }
        lastRequestPath = path ?? "/personCenter/index.html"
        // getUserConf embeds image/configuration data: the live official response is about
        // 2.23 MB. Keep ordinary device/verification responses on the smaller bound.
        let byteLimit = image ? 2_000_000 : (path == "/common/getUserConf" ? 8_000_000 : 1_000_000)
        let (data, _) = try await loadResponse(request, limit: byteLimit) { http in
            guard let final = http.url else { throw WUSTOperation.registerPasskey.issue(.missing, "responseURL") }
            guard PersonalCenterService.allowed(final), http.statusCode == 200, final.path == url.path else {
                if http.statusCode == 401 {
                    throw PasskeyRegistrationError.authenticationRequired
                }
                if (300..<400).contains(http.statusCode) { throw PasskeyRegistrationError.unexpectedRedirect }
                guard http.statusCode == 200 else { throw PasskeyRegistrationError.unexpectedStatusCode(http.statusCode) }
                throw PasskeyRegistrationError.unexpectedRedirect
            }
            if image, http.mimeType?.hasPrefix("image/") != true { throw WUSTOperation.registerPasskey.issue(.business(.invalidImage), "captcha") }
        }
        return data
    }

    private func loadResponse(
        _ request: URLRequest, limit: Int, validate: (HTTPURLResponse) throws -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await HTTPTransport().bounded(
                request, limit: limit, using: session, delegate: PasskeyRegistrationRedirectPolicy()
            ) { response in
                guard let http = response as? HTTPURLResponse else { throw WUSTOperation.registerPasskey.issue(.unexpectedContent, "http") }
                try validate(http)
            }
            try await checkActive()
            guard let http = response as? HTTPURLResponse else { throw WUSTOperation.registerPasskey.issue(.unexpectedContent, "http") }
            try ParsingDiagnostics.inspectPage(data)
            return (data, http)
        } catch HTTPError.responseTooLarge {
            throw PasskeyRegistrationError.responseTooLarge
        }
    }

    private static func validateCreationOptions(_ options: [String: Any]) throws {
        let op = WUSTOperation.registerPasskey
        _ = try AuthServerPasskeyService.challenge(options["challenge"], operation: op,
                                                   path: "datas.request.publicKeyCredentialCreationOptions.challenge")
        guard let rp = options["rp"] as? [String: Any] else {
            throw op.badField(options["rp"], "datas.request.publicKeyCredentialCreationOptions.rp", expected: [String: Any].self)
        }
        // Only an omitted ID inherits the origin. A malformed value must never select the default.
        if let value = rp["id"] {
            guard let id = value as? String, ["auth.wust.edu.cn", "wust.edu.cn"].contains(id) else {
                throw op.badField(value, "datas.request.publicKeyCredentialCreationOptions.rp.id", expected: String.self)
            }
        }
    }

    private static func credentialID(in data: Data) throws -> Data {
        guard data.count <= 128_000, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String, let bytes = AuthServerPasskeyService.decode(id), (1...4096).contains(bytes.count) else {
            throw WUSTOperation.registerPasskey.issue(.format, "credential.id")
        }
        return bytes
    }

    private static func validateCredential(_ data: Data, options: [String: Any]) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["type"] as? String == "public-key",
              let response = object["response"] as? [String: Any], let encoded = response["clientDataJSON"] as? String,
              let clientData = AuthServerPasskeyService.decode(encoded),
              let client = try JSONSerialization.jsonObject(with: clientData) as? [String: Any],
              client["type"] as? String == "webauthn.create", client["origin"] as? String == "https://auth.wust.edu.cn",
              client["challenge"] as? String == options["challenge"] as? String,
              client["crossOrigin"] == nil || client["crossOrigin"] as? Bool == false,
              let attestation = response["attestationObject"] as? String,
              let bytes = AuthServerPasskeyService.decode(attestation), !bytes.isEmpty else { throw WUSTOperation.registerPasskey.issue(.format, "attestationObject") }
        return object
    }

    private static func scalarString(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
        return nil
    }

    private static func identifier(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 16384 else { return nil }
        return text
    }

    private static func optionalIdentifier(_ value: Any?) throws -> String? {
        if value == nil || value is NSNull { return nil }
        guard let text = identifier(value) else {
            throw WUSTOperation.registerPasskey.badField(value, "datas.request.sessionToken", expected: String.self)
        }
        return text
    }

    private static func businessCode(_ object: [String: Any]) throws -> String {
        guard let code = scalarString(object["code"]) else { throw WUSTOperation.registerPasskey.badField(object["code"], "code", expected: Int.self) }
        return code
    }

    private static func requireSuccess(_ object: [String: Any]) throws {
        let code = try businessCode(object)
        if code == "2106040302" { throw PasskeyRegistrationError.authenticationRequired }
        guard code == "0" else { throw PasskeyRegistrationError.rejected(code: safeCode(code)) }
    }

    private static func safeCode(_ value: String) -> String {
        value.range(of: #"\A[A-Za-z0-9_-]{1,48}\z"#, options: .regularExpression) != nil ? value : "UNKNOWN"
    }

    private static func mask(_ text: String?, email: Bool) -> String? {
        guard let text, !text.isEmpty else { return nil }
        if text.contains("*") { return String(text.prefix(120)) }
        if email, let at = text.firstIndex(of: "@") { return String(text.prefix(1)) + "***" + String(text[at...].prefix(100)) }
        guard text.count > 5 else { return "***" }
        return String(text.prefix(3)) + "****" + String(text.suffix(2))
    }
}

private final class PasskeyRegistrationRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.httpMethod == "GET" && request.url.map(PersonalCenterService.allowed) == true ? request : nil)
    }
}
