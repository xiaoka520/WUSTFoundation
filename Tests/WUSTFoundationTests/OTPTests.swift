import Foundation
import Security
import Testing
@testable import WUSTFoundation

/// Minimal vectors: RFC 6238 appendix B (SHA1, 8 digits, 20-byte seed "12345678901234567890").
struct OTPTests {
    private let seed = Data("12345678901234567890".utf8)
    private let parameters = TOTPParameters(digits: 8, period: 30, algorithm: .sha1)

    @Test func failedKeychainMigrationLeavesPreviousRecord() {
        var removedPrevious = false
        #expect(throws: OTPSecretStoreError.keychain(errSecInteractionNotAllowed)) {
            try KeychainOTPSecretStore.writeBeforeRemovingPrevious(
                update: { errSecItemNotFound },
                add: { errSecInteractionNotAllowed },
                removePrevious: { removedPrevious = true }
            )
        }
        #expect(!removedPrevious)
    }

    @Test func successfulKeychainMigrationWritesBeforeCleanup() throws {
        var operations: [String] = []
        try KeychainOTPSecretStore.writeBeforeRemovingPrevious(
            update: {
                operations.append("update")
                return errSecItemNotFound
            },
            add: {
                operations.append("add")
                return errSecSuccess
            },
            removePrevious: { operations.append("remove") }
        )
        #expect(operations == ["update", "add", "remove"])
    }

    @Test(arguments: [(59, "94287082"), (1_111_111_109, "07081804"), (1_234_567_890, "89005924"),
                       (2_000_000_000, "69279037"), (20_000_000_000, "65353130")])
    func rfc6238VectorsSHA1(_ seconds: Int, _ expected: String) throws {
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        #expect(try TOTPGenerator.code(seed: seed, parameters: parameters, at: date) == expected)
    }

    @Test func localConfirmationToleratesOneStepEitherSideButNotTwo() throws {
        let secret = try OTPSecret(seed: Data("synthetic-seed-0001".utf8))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let current = try secret.code(at: now)
        #expect(WUSTLoginClient.otpCode(current, matches: secret, at: now))
        let next = try secret.code(at: now.addingTimeInterval(30))
        let previous = try secret.code(at: now.addingTimeInterval(-30))
        let twoSteps = try secret.code(at: now.addingTimeInterval(60))
        #expect(WUSTLoginClient.otpCode(next, matches: secret, at: now))
        #expect(WUSTLoginClient.otpCode(previous, matches: secret, at: now))
        if twoSteps != current && twoSteps != next && twoSteps != previous {
            #expect(!WUSTLoginClient.otpCode(twoSteps, matches: secret, at: now))
        }
        #expect(!WUSTLoginClient.otpCode("12345", matches: secret, at: now))
    }

    @Test func uriParsingDefaultsAndExplicitParameters() throws {
        let standard = try OTPURIImporter.parse("otpauth://totp/WUST:100000000000?secret=JBSWY3DPEHPK3PXP&issuer=WUST")
        // Base32 "JBSWY3DPEHPK3PXP" decodes to 48 65 6c 6c 6f 21 de ad be ef ("Hello!" + 4 bytes).
        #expect(Array(standard.seed) == [0x48, 0x65, 0x6c, 0x6c, 0x6f, 0x21, 0xde, 0xad, 0xbe, 0xef])
        #expect(standard.parameters == TOTPParameters.schoolDefault)
        #expect(standard.issuer == "WUST")
        #expect(standard.accountLabel == "100000000000")
        let explicit = try OTPURIImporter.parse("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=8&period=60&algorithm=SHA256")
        #expect(explicit.parameters == TOTPParameters(digits: 8, period: 60, algorithm: .sha256))
        let wrapped = try OTPURIImporter.parse("https://x.invalid/bind?uri=otpauth%3A%2F%2Ftotp%2Fx%3Fsecret%3DJBSWY3DPEHPK3PXP")
        #expect(wrapped.seed == standard.seed)
        #expect(throws: OTPImportError.self) { try OTPURIImporter.parse("https://portal.wust.edu.cn/") }
        #expect(throws: OTPImportError.self) { try OTPURIImporter.parsePayload("JBSWY3DPEHPK3PXP") }
        #expect(throws: OTPImportError.self) { try OTPURIImporter.parse("otpauth://totp/x?secret=%%%") }
        // Plain parameter text (the school's payload minus the scheme) goes through the same entry point.
        let plain = try OTPURIImporter.parsePayload("secret=JBSWY3DPEHPK3PXP&period=60&digits=8")
        #expect(plain.parameters == TOTPParameters(digits: 8, period: 60, algorithm: .sha1))
        #expect(plain.seed == standard.seed)
        // Duplicated or malformed critical parameters are rejected, never defaulted.
        #expect(throws: OTPImportError.invalidParameters) { try OTPURIImporter.parsePayload("secret=JBSWY3DPEHPK3PXP&secret=JBSWY3DPEHPK3PXP") }
        #expect(throws: OTPImportError.invalidParameters) { try OTPURIImporter.parsePayload("secret=JBSWY3DPEHPK3PXP&digits=bad") }
        #expect(throws: OTPImportError.invalidParameters) { try OTPURIImporter.parsePayload("secret=JBSWY3DPEHPK3PXP&period=0") }
        #expect(throws: OTPImportError.invalidParameters) { try OTPURIImporter.parsePayload("secret=JBSWY3DPEHPK3PXP&digits=9") }
        #expect(throws: TOTPError.invalidParameters) { try OTPSecret(seed: Data([1]), parameters: TOTPParameters(digits: 8, period: .nan)) }
        #expect(throws: TOTPError.invalidParameters) { try TOTPGenerator.code(seed: Data([1]), parameters: TOTPParameters(period: .infinity), at: Date()) }
        #expect(try TOTPGenerator.code(seed: Data([1]), parameters: .schoolDefault, at: Date(timeIntervalSince1970: -5)) != "")
        // data: URL must be validated and base64-decoded here (not just split at the comma).
        let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
        #expect(throws: OTPQRCodeError.qrCodeNotFound) { try OTPQRCodeImporter.decodePayload(fromImageData: Data("data:image/png;base64,\(tinyPNG.base64EncodedString())".utf8)) }
        #expect(throws: OTPQRCodeError.invalidImage) { try OTPQRCodeImporter.decodePayload(fromImageData: Data("data:image/png;base64,%%%%".utf8)) }
        #expect(throws: OTPQRCodeError.invalidImage) { try OTPQRCodeImporter.decodePayload(fromImageData: Data("data:text/plain;base64,AAAA".utf8)) }
        #expect(throws: OTPQRCodeError.qrCodeNotFound) { try OTPQRCodeImporter.decodePayload(fromImageData: tinyPNG) }
    }

    @Test func secretsNeverLeakThroughDescriptionsAndStoreRoundTrips() throws {
        let secret = try OTPURIImporter.parse("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP")
        let text = "\(secret) \(String(reflecting: secret))"
        #expect(!text.contains("JBSWY3DPEHPK3PXP"))
        #expect(!text.contains("otpauth"))
        let store = InMemoryOTPSecretStore()
        #expect(try store.load(account: "100000000000", host: "auth.wust.edu.cn") == nil)
        try store.save(secret, account: "100000000000", host: "Auth.WUST.edu.cn")
        #expect(try store.load(account: "100000000000", host: "auth.wust.edu.cn") == secret)
        #expect(try store.load(account: "other", host: "auth.wust.edu.cn") == nil)
        try store.delete(account: "100000000000", host: "auth.wust.edu.cn")
        #expect(try store.load(account: "100000000000", host: "auth.wust.edu.cn") == nil)
        // Keychain record round trip (same bytes the default store persists), including a period
        // that no longer fits UInt8 and a 300 s upper bound.
        let record = try KeychainOTPSecretStore.Record(secret: secret)
        #expect(try KeychainOTPSecretStore.Record(data: record.encoded()).secret == secret)
        let wide = try OTPSecret(seed: Data([1, 2, 3]), parameters: TOTPParameters(digits: 6, period: 300), issuer: "WUST", accountLabel: "x")
        #expect(try KeychainOTPSecretStore.Record(data: try KeychainOTPSecretStore.Record(secret: wide).encoded()).secret == wide)
        // Truncated records never trap.
        let encoded = try record.encoded()
        for cut in 1..<encoded.count {
            #expect(throws: (any Error).self) { _ = try KeychainOTPSecretStore.Record(data: encoded.prefix(cut)) }
        }
        // Legacy version-1 record (period UInt8) still readable.
        var legacy = Data([1, 6, 30, 0, 0, 0])
        legacy.append(contentsOf: [0, 1]); legacy.append(Data([2]))
        #expect(try KeychainOTPSecretStore.Record(data: legacy).secret.parameters.period == 30)
        // In-memory keys are structured: no account/host concatenation collisions.
        try store.save(secret, account: "a@b", host: "c")
        #expect(try store.load(account: "a", host: "b@c") == nil)
    }
}
