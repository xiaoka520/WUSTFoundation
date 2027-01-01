#if canImport(Security) && canImport(LocalAuthentication)
import CoreFoundation
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// School WebAuthn authenticator with device-bound and synchronized key storage.
/// System verification with a Secure Enclave key remains the default policy.
/// This is not an Apple Passwords passkey and does not import or copy browser credentials.
@MainActor
public final class LocalPasskeyAuthenticator {
    /// 本地通行密钥请求或用户验证失败的原因。
    public enum Failure: Error, LocalizedError {
        /// 通行密钥请求无效或不属于学校官方来源。
        case invalidRequest
        /// 学校要求的认证器参数不受本机实现支持。
        case unsupportedAlgorithm
        /// 本机安全密钥不可用，请检查设备密码和 Secure Enclave 支持。
        case keyUnavailable
        /// 已取消系统身份验证。
        case cancelled
        /// 本地密钥读写失败，关联值为系统错误码。
        case storage(OSStatus)
        /// 供调用方展示的本地化错误说明。
        public var errorDescription: String? {
            switch self {
            case .invalidRequest: "通行密钥请求无效或不属于学校官方来源。"
            case .unsupportedAlgorithm: "学校要求的认证器参数不受本机实现支持。"
            case .keyUnavailable: "本机安全密钥不可用，请检查设备密码和 Secure Enclave 支持。"
            case .cancelled: "已取消系统身份验证。"
            case .storage(let code): "系统密钥操作失败（OSStatus \(code)）。"
            }
        }
    }

    private struct Record: Codable {
        let id: Data
        let user: Data
        let rp: String
        var softwareKey: Data?
    }
    private static let service = "cn.wustfoundation.local-passkey.v1"
    private static let origin = "https://auth.wust.edu.cn"
    private var busy = false

    /// 本地通行密钥操作采用的用户验证方式。
    public enum VerificationMode: Sendable {
        /// Requests system user verification for each registration and assertion.
        case system
        /// Nonstandard school compatibility experiment: no system verification is performed,
        /// but assertions declare UP/UV. This is not WebAuthn-conformant user verification.
        case silentExperiment
        /// School compatibility mode backed by a software key in iCloud Keychain.
        /// Like silentExperiment, assertions declare UP/UV without an interactive check.
        case synchronizedSilent

        var requiresUserVerification: Bool { self == .system }
        var registrationFlags: UInt8 { requiresUserVerification ? 0x45 : 0x41 }
    }

    /// 当前选用的验证方式。
    public let verificationMode: VerificationMode
    /// 是否允许跨设备同步凭证。
    public let synchronizesCredentials: Bool

    /// 指定本地验证方式以及是否同步新凭证。
    public init(verificationMode: VerificationMode = .system, synchronizesCredentials: Bool = true) {
        self.verificationMode = verificationMode
        self.synchronizesCredentials = synchronizesCredentials
    }

    private var usesSynchronizedKey: Bool { verificationMode == .synchronizedSilent }

    /// Accepts creation options from the official page. No HTTP registration is submitted here.
    /// The caller must let the user explicitly submit the result to the school.
    public func create(optionsJSON: Data) async throws -> Data {
        do { return try await createCore(optionsJSON: optionsJSON) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func createCore(optionsJSON: Data) async throws -> Data {
        guard !busy else { throw Failure.invalidRequest }
        busy = true
        defer { busy = false }
        let options = try Self.object(optionsJSON)
        let challenge = try Self.bytes(options["challenge"], length: 16...1024)
        guard let rpObject = options["rp"] as? [String: Any] else { throw Failure.invalidRequest }
        let rp = rpObject["id"] as? String ?? "auth.wust.edu.cn"
        guard ["auth.wust.edu.cn", "wust.edu.cn"].contains(rp),
              let user = options["user"] as? [String: Any],
              let parameters = options["pubKeyCredParams"] as? [[String: Any]],
              parameters.contains(where: { ($0["type"] as? String) == "public-key" && ($0["alg"] as? Int) == -7 }) else {
            throw Failure.unsupportedAlgorithm
        }
        // No discovery/backup/enterprise attestation claims. The school's binding identifies
        // the credential explicitly; resident credentials aren't implemented by this prototype.
        if let selection = options["authenticatorSelection"] as? [String: Any],
           (selection["residentKey"] as? String == "required" || selection["requireResidentKey"] as? Bool == true) {
            throw Failure.unsupportedAlgorithm
        }
        let userID = try Self.bytes(user["id"], length: 1...64)
        if let excluded = options["excludeCredentials"] as? [[String: Any]] {
            for item in excluded {
                let id = try Self.bytes(item["id"], length: 1...4096)
                if try record(id: id) != nil { throw Failure.invalidRequest }
            }
        }
        let context = try await authenticationContext(reason: "为五颗蛋创建学校登录密钥")
        defer { context.invalidate() }
        try Task.checkCancellation()
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           verificationMode.requiresUserVerification ? [.privateKeyUsage, .userPresence] : [.privateKeyUsage], &error) else {
            throw Failure.keyUnavailable
        }
        var random = Data(count: 32)
        let randomStatus = random.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard randomStatus == errSecSuccess else { throw Failure.storage(randomStatus) }
        var attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecUseAuthenticationContext as String: context,
            kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Self.tag(random), kSecAttrAccessControl as String: access]
        ]
        if usesSynchronizedKey {
            attributes.removeValue(forKey: kSecAttrTokenID as String)
            attributes[kSecPrivateKeyAttrs as String] = [
                kSecAttrIsPermanent as String: false
            ]
        }
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw Failure.storage(error.map { OSStatus(CFErrorGetCode($0.takeRetainedValue())) } ?? errSecInternalError)
        }
        var keep = false
        defer {
            if !keep {
                if usesSynchronizedKey {
                    SecItemDelete(recordQuery(id: random) as CFDictionary)
                } else {
                    removeKey(id: random)
                }
            }
        }
        guard let publicKey = SecKeyCopyPublicKey(key),
              let exported = SecKeyCopyExternalRepresentation(publicKey, &error) as Data?,
              exported.count == 65, exported.first == 4 else { throw Failure.keyUnavailable }
        let clientData = try Self.clientData(type: "webauthn.create", challenge: challenge)
        // Verify the new key is usable before saving the local credential record.
        _ = try sign(key: key, data: Data(SHA256.hash(data: clientData)))
        try Task.checkCancellation()
        let cose = CBOR.map([
            (CBOR.integer(1), CBOR.integer(2)), (CBOR.integer(3), CBOR.integer(-7)),
            (CBOR.integer(-1), CBOR.integer(1)),
            (CBOR.integer(-2), CBOR.bytes(Data(exported.dropFirst().prefix(32)))),
            (CBOR.integer(-3), CBOR.bytes(Data(exported.suffix(32))))
        ])
        // Registration is an explicit foreground action; silent mode performs no UV.
        var registrationFlags = verificationMode.registrationFlags
        if usesSynchronizedKey { registrationFlags |= synchronizesCredentials ? 0x18 : 0x08 }
        var auth = Self.authData(rp: rp, flags: registrationFlags)
        auth.append(Data(repeating: 0, count: 16)) // None attestation's zero AAGUID.
        auth.append(contentsOf: [0, UInt8(random.count)])
        auth.append(random)
        auth.append(cose)
        let attestation = CBOR.map([
            (CBOR.text("fmt"), CBOR.text("none")),
            (CBOR.text("attStmt"), CBOR.map([])),
            (CBOR.text("authData"), CBOR.bytes(auth))
        ])
        var record = Record(id: random, user: userID, rp: rp)
        if usesSynchronizedKey {
            guard let raw = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
                throw Failure.keyUnavailable
            }
            record.softwareKey = raw
        }
        try save(record)
        keep = true
        return try JSONSerialization.data(withJSONObject: ["id": AuthServerPasskeyService.encode(random),
            "type": "public-key", "response": ["attestationObject": AuthServerPasskeyService.encode(attestation),
                "clientDataJSON": AuthServerPasskeyService.encode(clientData)], "clientExtensionResults": [String: String]()])
    }

    /// 检查指定同步凭证能否在本机读取和加载。不会注册、签名或联网。
    public func hasSynchronizedCredential(id: Data) throws -> Bool {
        guard usesSynchronizedKey, synchronizesCredentials, !id.isEmpty,
              let stored = try record(id: id), stored.id == id,
              ["auth.wust.edu.cn", "wust.edu.cn"].contains(stored.rp) else { return false }
        let context = LAContext()
        defer { context.invalidate() }
        _ = try signingKey(for: stored, context: context)
        return true
    }

    /// 使用本机凭证响应指定认证请求。断言只能交给发起挑战的服务。
    public func assert(_ request: AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion {
        do { return try await assertCore(request) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func assertCore(_ request: AuthServerPasskeyRequest) async throws -> AuthServerPasskeyAssertion {
        guard !busy, ["auth.wust.edu.cn", "wust.edu.cn"].contains(request.relyingPartyID),
              (16...1024).contains(request.challenge.count) else { throw Failure.invalidRequest }
        busy = true
        defer { busy = false }
        // This prototype requires explicit allowCredentials; no account-discovery UI is claimed.
        var selected: Record?
        for id in request.allowedCredentialIDs {
            if let found = try record(id: id), found.rp == request.relyingPartyID { selected = found; break }
        }
        guard let selected else { throw Failure.keyUnavailable }
        let context = try await authenticationContext(reason: "使用五颗蛋学校登录密钥")
        defer { context.invalidate() }
        try Task.checkCancellation()
        let key = try signingKey(for: selected, context: context)
        let clientData = try Self.clientData(type: "webauthn.get", challenge: request.challenge)
        // Silent experiment deliberately claims UP/UV without actual user verification.
        var flags: UInt8 = 0x05
        if usesSynchronizedKey { flags |= synchronizesCredentials ? 0x18 : 0x08 }
        let auth = Self.authData(rp: selected.rp, flags: flags)
        var signed = auth
        signed.append(Data(SHA256.hash(data: clientData)))
        let signature = try sign(key: key, data: signed)
        try Task.checkCancellation()
        return AuthServerPasskeyAssertion(credentialID: selected.id, authenticatorData: auth,
            clientDataJSON: clientData, signature: signature, userHandle: selected.user)
    }

    private func signingKey(for selected: Record, context: LAContext) throws -> SecKey {
        if usesSynchronizedKey {
            guard let raw = selected.softwareKey else { throw Failure.keyUnavailable }
            let attributes = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrKeySizeInBits as String: 256
            ] as CFDictionary
            guard let key = SecKeyCreateWithData(raw as CFData, attributes, nil) else { throw Failure.keyUnavailable }
            return key
        }
        let query: [String: Any] = [kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Self.tag(selected.id), kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true, kSecUseAuthenticationContext as String: context]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        guard status == errSecSuccess, let value else { throw Failure.storage(status) }
        return value as! SecKey
    }

    /// Removes only this app's local credential. Does not delete the school's device record.
    public func removeCredential(id: Data) throws {
        do { return try removeCredentialCore(id: id) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func removeCredentialCore(id: Data) throws {
        guard !busy, (1...4096).contains(id.count) else { throw Failure.invalidRequest }
        if usesSynchronizedKey {
            let status = SecItemDelete(recordQuery(id: id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage(status) }
            return
        }
        for query: [String: Any] in [
            [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Self.tag(id)],
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
             kSecAttrAccount as String: AuthServerPasskeyService.encode(id)]
        ] {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage(status) }
        }
    }

    /// Moves a software credential between local and synchronized Keychain storage.
    /// The destination is saved before the source is deleted; school registration is unchanged.
    public func moveCredential(id: Data, toSynchronized enabled: Bool) throws {
        do { return try moveCredentialCore(id: id, toSynchronized: enabled) }
        catch { throw WUSTOperation.registerPasskey.outward(error) }
    }

    func moveCredentialCore(id: Data, toSynchronized enabled: Bool) throws {
        guard !busy, usesSynchronizedKey, (1...4096).contains(id.count) else { throw Failure.invalidRequest }
        guard enabled != synchronizesCredentials else { return }
        guard let source = try record(id: id), source.softwareKey != nil else { throw Failure.keyUnavailable }
        let target = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent, synchronizesCredentials: enabled)
        let existing = try target.record(id: id)
        if let existing {
            guard existing.id == source.id, existing.user == source.user, existing.rp == source.rp,
                  existing.softwareKey == source.softwareKey else { throw Failure.invalidRequest }
        } else {
            try target.save(source)
        }
        do {
            try removeCredential(id: id)
        } catch {
            if existing == nil { do { try target.removeCredential(id: id) } catch { ParsingDiagnostics.recordFallback(WUSTFailureReason.saveFailed) } }
            throw error
        }
    }

    private func authenticationContext(reason: String) async throws -> LAContext {
        let context = LAContext()
        #if !os(watchOS)
        context.touchIDAuthenticationAllowableReuseDuration = 0
        #endif
        if verificationMode.requiresUserVerification {
            do {
                try await authorize(context, reason: reason)
            } catch {
                context.invalidate()
                throw error
            }
        } else {
            // Existing user-presence-protected keys fail instead of prompting.
            context.interactionNotAllowed = true
        }
        return context
    }

    private func authorize(_ context: LAContext, reason: String) async throws {
        let cancellation = ContextCancellation(context)
        try await withTaskCancellationHandler {
            do {
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { throw Failure.cancelled }
                try Task.checkCancellation()
            } catch { throw Failure.cancelled }
        } onCancel: { cancellation.cancel() }
    }

    @MainActor private final class ContextCancellation {
        let context: LAContext
        init(_ context: LAContext) { self.context = context }
        nonisolated func cancel() { Task { @MainActor in self.context.invalidate() } }
    }

    private func sign(key: SecKey, data: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, data as CFData, &error) as Data? else {
            throw Failure.keyUnavailable
        }
        return signature
    }

    private static func clientData(type: String, challenge: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["type": type, "challenge": AuthServerPasskeyService.encode(challenge),
                                                    "origin": origin, "crossOrigin": false])
    }
    private static func authData(rp: String, flags: UInt8) -> Data {
        var data = Data(SHA256.hash(data: Data(rp.utf8)))
        data.append(flags)
        data.append(contentsOf: [0, 0, 0, 0]) // Counter unsupported; WebAuthn allows a constant zero.
        return data
    }
    private static func tag(_ id: Data) -> Data { Data((service + "." + AuthServerPasskeyService.encode(id)).utf8) }
    private func removeKey(id: Data) {
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Self.tag(id)] as CFDictionary)
    }
    private func recordQuery(id: Data) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service, kSecAttrAccount as String: AuthServerPasskeyService.encode(id)]
        if usesSynchronizedKey {
            query[kSecAttrService as String] = Self.service + ".synchronized.v1"
            query[kSecAttrSynchronizable as String] = synchronizesCredentials
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    private func record(id: Data) throws -> Record? {
        var query = recordQuery(id: id)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw Failure.storage(status) }
        return try JSONDecoder().decode(Record.self, from: data)
    }

    private func save(_ record: Record) throws {
        var item = recordQuery(id: record.id)
        item[kSecAttrAccessible as String] = record.softwareKey == nil
            ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            : (synchronizesCredentials ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        item[kSecValueData as String] = try JSONEncoder().encode(record)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.storage(status) }
    }
    private static func object(_ data: Data) throws -> [String: Any] {
        guard data.count < 128_000, let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.invalidRequest
        }
        return value
    }
    private static func bytes(_ value: Any?, length: ClosedRange<Int>) throws -> Data {
        guard let text = value as? String, let data = AuthServerPasskeyService.decode(text), length.contains(data.count) else {
            throw Failure.invalidRequest
        }
        return data
    }
}

/// Minimal deterministic CBOR writer for COSE P-256 keys and none-attestation objects.
enum CBOR {
    static func head(_ major: UInt8, _ n: UInt64) -> Data {
        if n < 24 { return Data([major << 5 | UInt8(n)]) }
        let width = n <= 255 ? 1 : n <= 65_535 ? 2 : n <= UInt32.max ? 4 : 8
        var bytes = Data([major << 5 | (width == 1 ? 24 : width == 2 ? 25 : width == 4 ? 26 : 27)])
        for shift in stride(from: (width - 1) * 8, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: n >> shift)) }
        return bytes
    }
    static func integer(_ n: Int) -> Data { head(n >= 0 ? 0 : 1, UInt64(n >= 0 ? n : -(n + 1))) }
    static func bytes(_ value: Data) -> Data { head(2, UInt64(value.count)) + value }
    static func text(_ value: String) -> Data { let data = Data(value.utf8); return head(3, UInt64(data.count)) + data }
    static func map(_ entries: [(Data, Data)]) -> Data {
        entries.reduce(into: head(5, UInt64(entries.count))) { $0.append($1.0); $0.append($1.1) }
    }
}
#endif
