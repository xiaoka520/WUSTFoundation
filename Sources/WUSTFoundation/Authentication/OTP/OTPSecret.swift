import CryptoKit
import Foundation
import Security
import Vision

// MARK: - Parameters

/// TOTP parameters. Verified for the school's "数盾OTP" token by decoding the real binding QR
/// (structure only): a standard `otpauth://totp/…?secret=…&issuer=…` without explicit
/// digits/period/algorithm, i.e. the RFC 6238 defaults: 6 digits, 30 s, HMAC-SHA1.
public struct TOTPParameters: Sendable, Equatable {
    public static let supportedDigits: ClosedRange<Int> = 6...8
    public static let supportedPeriods: ClosedRange<Int> = 1...300

    public var digits: Int
    /// Whole seconds per step. Only integer values are accepted so storage is lossless.
    public var period: TimeInterval
    public var algorithm: Algorithm

    public enum Algorithm: String, Sendable, Equatable {
        case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512"
    }

    public init(digits: Int = 6, period: TimeInterval = 30, algorithm: Algorithm = .sha1) {
        self.digits = digits
        self.period = period
        self.algorithm = algorithm
    }

    /// Whole-second period, or nil when not finite / not integral / out of range. Never traps.
    public static func periodSeconds(_ period: TimeInterval) -> Int? {
        guard period.isFinite, period == period.rounded(.towardZero), supportedPeriods.contains(Int(exactly: period) ?? -1) else { return nil }
        return Int(period)
    }

    public var isValid: Bool { Self.supportedDigits.contains(digits) && Self.periodSeconds(period) != nil }

    public static let schoolDefault = TOTPParameters()
}

public enum TOTPError: Error, Sendable, Equatable, LocalizedError {
    case invalidParameters
    case invalidSeed

    public var errorDescription: String? {
        switch self {
        case .invalidParameters: "动态令牌参数无效。"
        case .invalidSeed: "动态令牌密钥无效。"
        }
    }
}

/// RFC 6238 TOTP. Pure function of (seed, parameters, time) so the same code can be
/// regenerated for any time step, which is needed for clock-skew checks.
public enum TOTPGenerator {
    public static func code(seed: Data, parameters: TOTPParameters, at date: Date) throws -> String {
        guard let period = TOTPParameters.periodSeconds(parameters.period) else { throw TOTPError.invalidParameters }
        guard !seed.isEmpty else { throw TOTPError.invalidSeed }
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { throw TOTPError.invalidParameters }
        let step = floor(seconds / TimeInterval(period))
        let counter = step <= 0 ? 0 : (step >= 1e18 ? UInt64.max : UInt64(step))
        return try hotp(seed: seed, parameters: parameters, counter: counter)
    }

    public static func hotp(seed: Data, parameters: TOTPParameters, counter: UInt64) throws -> String {
        guard parameters.isValid, !seed.isEmpty else { throw TOTPError.invalidParameters }
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let mac: [UInt8]
        switch parameters.algorithm {
        case .sha1: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: seed)))
        case .sha256: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: seed)))
        case .sha512: mac = Array(HMAC<SHA512>.authenticationCode(for: message, using: SymmetricKey(data: seed)))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        guard offset + 3 < mac.count - 1 else { throw TOTPError.invalidParameters }
        var binary: UInt64 = UInt64(mac[offset] & 0x7f) << 24
        binary |= UInt64(mac[offset + 1]) << 16
        binary |= UInt64(mac[offset + 2]) << 8
        binary |= UInt64(mac[offset + 3])
        var modulus: UInt64 = 1
        for _ in 0..<parameters.digits { modulus *= 10 }
        return String(format: "%0\(parameters.digits)d", binary % modulus)
    }
}

// MARK: - Secret

/// A TOTP secret held in memory only. Never printed, logged, or included in descriptions.
public struct OTPSecret: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let seed: Data
    public let parameters: TOTPParameters
    public let issuer: String?
    public let accountLabel: String?

    /// Never traps: invalid parameters raise `invalidParameters` instead.
    public init(seed: Data, parameters: TOTPParameters = .schoolDefault, issuer: String? = nil, accountLabel: String? = nil) throws {
        guard !seed.isEmpty, seed.count <= 1024 else { throw TOTPError.invalidSeed }
        guard parameters.isValid else { throw TOTPError.invalidParameters }
        self.seed = seed
        self.parameters = parameters
        self.issuer = issuer.map { String($0.prefix(255)) }
        self.accountLabel = accountLabel.map { String($0.prefix(255)) }
    }

    public var description: String { "OTPSecret(<redacted>, \(parameters.digits) digits, \(TOTPParameters.periodSeconds(parameters.period) ?? 0) s, \(parameters.algorithm.rawValue))" }
    public var debugDescription: String { description }

    public func code(at date: Date = Date()) throws -> String {
        try TOTPGenerator.code(seed: seed, parameters: parameters, at: date)
    }
}

// MARK: - URI parsing

public enum OTPImportError: Error, Sendable, Equatable, LocalizedError {
    case empty
    case notAnOTPURI
    case invalidParameters
    case invalidSeed
    /// The payload decoded from the QR image is not a standard otpauth URI and its text does
    /// not state TOTP parameters. Nothing is guessed.
    case unsupportedPayload

    public var errorDescription: String? {
        switch self {
        case .empty: "内容为空。"
        case .notAnOTPURI: "不是动态令牌链接（otpauth://）。"
        case .invalidParameters: "动态令牌链接参数无效。"
        case .invalidSeed: "动态令牌密钥无法解码。"
        case .unsupportedPayload: "二维码或链接不是标准动态令牌格式，暂不支持自动导入；请用官方小程序扫码。"
        }
    }
}

/// One entry point for every text form (`otpauth://` URI, URL-encoded wrapper, plain
/// `secret=…&period=…` query). Duplicated or malformed critical parameters are rejected.
public enum OTPURIImporter {
    public static func parse(_ text: String) throws -> OTPSecret {
        try parsePayload(text)
    }

    public static func parsePayload(_ text: String) throws -> OTPSecret {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OTPImportError.empty }

        // 1. URL-encoded wrapper: https://…?uri=otpauth%3A%2F%2F… (decode once, recurse once).
        if !trimmed.lowercased().contains("otpauth://"), let components = URLComponents(string: trimmed),
           let nested = components.queryItems?.compactMap({ $0.value }).first(where: { $0.lowercased().contains("otpauth://") }) {
            return try parseOTPAuth(nested)
        }

        // 2. otpauth:// anywhere in the text (stop at whitespace/quote).
        if let range = trimmed.range(of: "otpauth://", options: .caseInsensitive) {
            var candidate = String(trimmed[range.lowerBound...])
            if let end = candidate.firstIndex(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) { candidate = String(candidate[..<end]) }
            return try parseOTPAuth(candidate)
        }

        // 3. Plain parameter text `secret=…&period=…` (the school's payload minus the scheme,
        //    or a vendor link that carries the key in a query string). Rebuilt as a proper URI.
        let queryText = trimmed.contains("?") ? String(trimmed[trimmed.index(after: trimmed.firstIndex(of: "?")!)...]) : trimmed
        let items = Self.queryItems(queryText)
        if items.contains(where: { $0.name.lowercased() == "secret" }) {
            let rebuilt = "otpauth://totp/?" + items.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
            return try parseOTPAuth(rebuilt)
        }

        // A bare base32 string is ambiguous (could be anything): reject rather than guess.
        throw OTPImportError.unsupportedPayload
    }

    /// Parses `otpauth://totp/<label>?secret=…&issuer=…&digits=…&period=…&algorithm=…`.
    /// `otpauth` is not a registered scheme on all platforms, so the URI is parsed by hand.
    static func parseOTPAuth(_ uri: String) throws -> OTPSecret {
        guard uri.lowercased().hasPrefix("otpauth://") else { throw OTPImportError.notAnOTPURI }
        let body = String(uri.dropFirst("otpauth://".count))
        let authority: String, query: String
        if let index = body.firstIndex(of: "?") {
            authority = String(body[..<index]); query = String(body[body.index(after: index)...])
        } else { authority = body; query = "" }
        let authorityParts = authority.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard authorityParts.first?.lowercased() == "totp" else { throw OTPImportError.notAnOTPURI }

        var issuer: String?
        var label: String?
        if authorityParts.count > 1, !authorityParts[1].isEmpty {
            let decoded = String(authorityParts[1]).removingPercentEncoding ?? String(authorityParts[1])
            if let colon = decoded.firstIndex(of: ":") {
                issuer = String(decoded[..<colon]).trimmingCharacters(in: .whitespaces)
                label = String(decoded[decoded.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            } else { label = decoded }
        }

        let items = Self.queryItems(query)
        // Critical parameters must appear exactly once; nothing is defaulted silently.
        func single(_ name: String) throws -> String? {
            let matches = items.filter { $0.name.lowercased() == name }
            guard matches.count <= 1 else { throw OTPImportError.invalidParameters }
            return matches.first?.value
        }
        guard let seedBase32 = try single("secret"), !seedBase32.isEmpty else { throw OTPImportError.invalidSeed }
        if let value = try single("issuer"), !value.isEmpty { issuer = value }

        var parameters = TOTPParameters.schoolDefault
        if let digitsText = try single("digits") {
            guard let digits = Int(digitsText), TOTPParameters.supportedDigits.contains(digits) else { throw OTPImportError.invalidParameters }
            parameters.digits = digits
        }
        if let periodText = try single("period") {
            guard let period = Double(periodText), let seconds = TOTPParameters.periodSeconds(period) else { throw OTPImportError.invalidParameters }
            parameters.period = TimeInterval(seconds)
        }
        if let algorithmText = try single("algorithm") {
            switch algorithmText.uppercased() {
            case "SHA1", "": parameters.algorithm = .sha1
            case "SHA256": parameters.algorithm = .sha256
            case "SHA512": parameters.algorithm = .sha512
            default: throw OTPImportError.invalidParameters
            }
        }
        guard let seed = Data(base32Encoded: seedBase32) else { throw OTPImportError.invalidSeed }
        return try OTPSecret(seed: seed, parameters: parameters, issuer: issuer, accountLabel: label)
    }

    /// Splits `a=1&b=2` with percent-decoding, preserving duplicates so callers can reject them.
    static func queryItems(_ query: String) -> [(name: String, value: String?)] {
        guard !query.isEmpty else { return [] }
        return URLComponents(string: "https://x.invalid/?" + query)?.queryItems?.map { ($0.name, $0.value) } ?? []
    }
}

private extension Data {
    /// RFC 4648 base32 (padding optional; case-insensitive; ignores whitespace and hyphens).
    init?(base32Encoded string: String) {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let cleaned = string.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard !cleaned.isEmpty, cleaned.allSatisfy({ alphabet.contains($0) || $0 == "=" }) else { return nil }
        var bits = 0
        var accumulator = 0
        var output = Data()
        for char in cleaned {
            if char == "=" { break }
            guard let value = alphabet.firstIndex(of: char) else { return nil }
            accumulator = (accumulator << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((accumulator >> bits) & 0xff))
            }
        }
        guard !output.isEmpty else { return nil }
        self = output
    }
}

// MARK: - QR image

public enum OTPQRCodeError: Error, Sendable, Equatable, LocalizedError {
    case invalidImage
    case qrCodeNotFound
    case ambiguousQRCodes
    case unsupportedPayload

    public var errorDescription: String? {
        switch self {
        case .invalidImage: "二维码图像无法读取。"
        case .qrCodeNotFound: "图像中没有二维码。"
        case .ambiguousQRCodes: "图像中有多个二维码。"
        case .unsupportedPayload: "二维码不是标准动态令牌格式，暂不支持自动导入。"
        }
    }
}

/// Decodes the QR image served by `getOtpToken.do` (base64 JPEG) and imports its payload.
/// Accepts raw JPEG/PNG bytes or a `data:image/…;base64,…` URL.
public enum OTPQRCodeImporter {
    public static func importSecret(fromImageData data: Data) throws -> OTPSecret {
        let payload = try decodePayload(fromImageData: data)
        do { return try OTPURIImporter.parsePayload(payload) }
        catch let error as OTPImportError {
            if case .unsupportedPayload = error { throw OTPQRCodeError.unsupportedPayload }
            throw error
        }
    }

    /// The decoded QR text. Callers must treat it as sensitive: it may contain the seed.
    public static func decodePayload(fromImageData data: Data) throws -> String {
        let image = try imageData(data)
        guard !image.isEmpty, image.count <= 20_000_000 else { throw OTPQRCodeError.invalidImage }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do { try VNImageRequestHandler(data: image).perform([request]) }
        catch { throw OTPQRCodeError.invalidImage }
        let payloads = Set((request.results ?? []).compactMap { $0.payloadStringValue }.filter { !$0.isEmpty })
        guard !payloads.isEmpty else { throw OTPQRCodeError.qrCodeNotFound }
        guard payloads.count == 1, let payload = payloads.first else { throw OTPQRCodeError.ambiguousQRCodes }
        return payload
    }

    /// Raw image bytes pass through. A data URL must be `data:image/<type>;base64,<payload>`,
    /// is length-bounded, and is base64-decoded here (the comma was never stripped before).
    static func imageData(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= 30_000_000 else { throw OTPQRCodeError.invalidImage }
        guard let head = String(data: data.prefix(64), encoding: .ascii), head.lowercased().hasPrefix("data:") else { return data }
        guard let commaIndex = data.firstIndex(of: UInt8(ascii: ",")) else { throw OTPQRCodeError.invalidImage }
        let header = String(decoding: data[data.startIndex..<commaIndex], as: UTF8.self)
        guard header.lowercased().hasPrefix("data:image/"), header.lowercased().contains(";base64") else { throw OTPQRCodeError.invalidImage }
        let payload = Data(data[data.index(after: commaIndex)...])
        guard !payload.isEmpty, payload.count <= 20_000_000, let decoded = Data(base64Encoded: payload, options: [.ignoreUnknownCharacters]) else {
            throw OTPQRCodeError.invalidImage
        }
        return decoded
    }
}

// MARK: - Storage

/// Where a confirmed OTP secret lives. Isolated per school host and account by the default
/// Keychain implementation. Secrets never go to source, UserDefaults, JSON files or logs.
public protocol OTPSecretStore: Sendable {
    func load(account: String, host: String) throws -> OTPSecret?
    func save(_ secret: OTPSecret, account: String, host: String) throws
    func delete(account: String, host: String) throws
}

public enum OTPSecretStoreError: Error, Sendable, Equatable, LocalizedError {
    case keychain(OSStatus)
    case malformedRecord

    public var errorDescription: String? {
        switch self {
        case .keychain(let status): "钥匙串读写失败（\(status)）。"
        case .malformedRecord: "保存的令牌记录损坏。"
        }
    }
}

/// Keychain-backed default store: generic password items, service `WUSTFoundation.OTP.<host>`,
/// account = login account. The secret is stored as raw bytes with its parameters, never as the
/// full otpauth URI.
///
/// `synchronised` (default) stores through iCloud Keychain (`AfterFirstUnlock`), so a device on
/// the same Apple ID uses the same token without re-binding. When off, the item is device-only
/// (`AfterFirstUnlockThisDeviceOnly`). Switching either way migrates the existing record.
/// Device-only records written by earlier builds are migrated on first read.
public struct KeychainOTPSecretStore: OTPSecretStore {
    public init(synchronised: Bool = true) { self.synchronised = synchronised }

    private let synchronised: Bool
    private var accessible: CFString { synchronised ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    public func load(account: String, host: String) throws -> OTPSecret? {
        if let secret = try loadItem(baseQuery: baseQuery(account: account, host: host, synchronised: synchronised)) { return secret }
        // Not in the requested store: pick up a record left by the other setting or an older build.
        guard let secret = try loadItem(baseQuery: baseQuery(account: account, host: host, synchronised: !synchronised))
                ?? (try loadItem(baseQuery: legacyQuery(account: account, host: host))) else { return nil }
        try save(secret, account: account, host: host)
        try? deleteOther(account: account, host: host)
        return secret
    }

    public func save(_ secret: OTPSecret, account: String, host: String) throws {
        try deleteOther(account: account, host: host)
        let record = try Record(secret: secret).encoded()
        let base = baseQuery(account: account, host: host, synchronised: synchronised)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: record] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = record
            item[kSecAttrAccessible as String] = accessible
            let add = SecItemAdd(item as CFDictionary, nil)
            guard add == errSecSuccess else { throw OTPSecretStoreError.keychain(add) }
            return
        }
        guard status == errSecSuccess else { throw OTPSecretStoreError.keychain(status) }
    }

    public func delete(account: String, host: String) throws {
        try deleteOther(account: account, host: host)
        let status = SecItemDelete(baseQuery(account: account, host: host, synchronised: synchronised) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw OTPSecretStoreError.keychain(status) }
    }

    private func loadItem(baseQuery: [String: Any]) throws -> OTPSecret? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw OTPSecretStoreError.keychain(status) }
        guard let data = item as? Data else { throw OTPSecretStoreError.malformedRecord }
        return try Record(data: data).secret
    }

    /// Removes records outside the current setting: the opposite synchronised flag, and the
    /// unflagged item written by builds predating synchronisation (no-op when there is none).
    private func deleteOther(account: String, host: String) throws {
        for query in [baseQuery(account: account, host: host, synchronised: !synchronised), legacyQuery(account: account, host: host)] {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw OTPSecretStoreError.keychain(status) }
        }
    }

    private func baseQuery(account: String, host: String, synchronised: Bool) -> [String: Any] {
        var query = legacyQuery(account: account, host: host)
        query[kSecAttrSynchronizable as String] = synchronised
        return query
    }

    /// Query without the synchronisable flag; matches only items that carry no flag at all.
    private func legacyQuery(account: String, host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "WUSTFoundation.OTP." + host.lowercased(),
         kSecAttrAccount as String: account]
    }

    /// Versioned binary record, every length checked before it is read:
    /// version(1)=2 | digits(1) | period(4, UInt32 BE) | algorithm(1) |
    /// issuerLen(1) issuer | labelLen(1) label | seedLen(2) seed.
    /// Version 1 (period UInt8) is still readable for records written by the earlier build.
    struct Record {
        let secret: OTPSecret
        static let currentVersion: UInt8 = 2

        init(secret: OTPSecret) { self.secret = secret }

        init(data: Data) throws {
            self = try Self.decode(data)
        }

        private static func decode(_ data: Data) throws -> Record {
            var index = 0
            func byte() throws -> UInt8 {
                guard index < data.count else { throw OTPSecretStoreError.malformedRecord }
                defer { index += 1 }
                return data[index]
            }
            func take(_ count: Int) throws -> Data {
                guard count >= 0, index + count <= data.count else { throw OTPSecretStoreError.malformedRecord }
                defer { index += count }
                return data.subdata(in: index..<index + count)
            }
            let version = try byte()
            guard version == 1 || version == currentVersion else { throw OTPSecretStoreError.malformedRecord }
            let digits = Int(try byte())
            let period: Int
            if version == 1 { period = Int(try byte()) } else {
                period = Int(try take(4).withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
            }
            guard let algorithm = [TOTPParameters.Algorithm.sha1, .sha256, .sha512][safe: Int(try byte())] else {
                throw OTPSecretStoreError.malformedRecord
            }
            let issuer = try String(decoding: take(Int(try byte())), as: UTF8.self)
            let label = try String(decoding: take(Int(try byte())), as: UTF8.self)
            let seedLength = Int(try take(2).withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self)) })
            let seed = try take(seedLength)
            guard index == data.count else { throw OTPSecretStoreError.malformedRecord }
            let secret = try OTPSecret(seed: seed,
                parameters: TOTPParameters(digits: digits, period: TimeInterval(period), algorithm: algorithm),
                issuer: issuer.isEmpty ? nil : issuer, accountLabel: label.isEmpty ? nil : label)
            return Record(secret: secret)
        }

        func encoded() throws -> Data {
            guard let period = TOTPParameters.periodSeconds(secret.parameters.period), period <= Int(UInt32.max) else {
                throw TOTPError.invalidParameters
            }
            let issuer = Data((secret.issuer ?? "").utf8.prefix(255)), label = Data((secret.accountLabel ?? "").utf8.prefix(255))
            guard secret.seed.count <= Int(UInt16.max) else { throw TOTPError.invalidSeed }
            var out = Data([Self.currentVersion, UInt8(secret.parameters.digits)])
            out.append(contentsOf: withUnsafeBytes(of: UInt32(period).bigEndian) { Data($0) })
            out.append(UInt8([TOTPParameters.Algorithm.sha1, .sha256, .sha512].firstIndex(of: secret.parameters.algorithm) ?? 0))
            out.append(UInt8(issuer.count)); out.append(issuer)
            out.append(UInt8(label.count)); out.append(label)
            out.append(contentsOf: withUnsafeBytes(of: UInt16(secret.seed.count).bigEndian) { Data($0) })
            out.append(secret.seed)
            return out
        }
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// In-memory store for previews/tests. Never persists. Keys are structured to avoid collisions.
public final class InMemoryOTPSecretStore: OTPSecretStore, @unchecked Sendable {
    private struct Key: Hashable { let account: String; let host: String }
    private let lock = NSLock()
    private var items: [Key: OTPSecret] = [:]
    public init() {}
    private func key(_ account: String, _ host: String) -> Key { Key(account: account, host: host.lowercased()) }
    public func load(account: String, host: String) throws -> OTPSecret? {
        lock.lock(); defer { lock.unlock() }
        return items[key(account, host)]
    }
    public func save(_ secret: OTPSecret, account: String, host: String) throws {
        lock.lock(); defer { lock.unlock() }
        items[key(account, host)] = secret
    }
    public func delete(account: String, host: String) throws {
        lock.lock(); defer { lock.unlock() }
        items[key(account, host)] = nil
    }
}
