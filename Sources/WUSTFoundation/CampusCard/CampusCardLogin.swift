import Foundation
import ImageIO

/// Fetch a new challenge after any failed attempt. No automatic retries or token renewal.
public struct CampusCardLogin: Sendable {
    public let imageData: Data
    private let id: String
    private let http: CampusCardHTTP

    /// Keep the leading zeroes of a typed or pasted campus card PIN.
    public static func passwordInput(_ text: String) -> String {
        String(text.lazy.filter { "0123456789".contains($0) }.prefix(6))
    }

    public static func isValidPassword(_ password: String) -> Bool {
        password.utf8.count == 6 && password.utf8.allSatisfy { (48...57).contains($0) }
    }

    public static func challenge() async throws -> Self {
        try await readableChallenge(session: URLSession(configuration: .ephemeral))
    }

    /// No discard-count limit: cancellation and request errors stop the image-only loop.
    static func readableChallenge(session: URLSession) async throws -> Self {
        while true {
            try Task.checkCancellation()
            let candidate: Self
            do { candidate = try await challenge(session: session) }
            catch {
                // URLSession may report URLError.cancelled when cancellation arrives mid-request.
                try Task.checkCancellation()
                throw error
            }
            if try await isClipped(candidate.imageData) == false { return candidate }
            // Avoid a tight request loop if a stream of images remains unusable.
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private static func isClipped(_ bytes: Data) async throws -> Bool {
        try Task.checkCancellation()
        let clipped = try await Task.detached(priority: .userInitiated) {
            try CampusCardCaptchaRecognizer().hasSuspectedClipping(imageData: bytes)
        }.value
        try Task.checkCancellation()
        return clipped
    }

    static func challenge(session: URLSession) async throws -> Self {
        let http = CampusCardHTTP(session: session)
        let id = String(UUID().uuidString.prefix(8))
        let data = try await http.send("home/imgCode?id=\(id)")
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw CampusCardError.invalidResponse }
        return Self(imageData: data, id: id, http: http)
    }

    /// Recognize only this challenge. No credentials are submitted by recognition.
    public func recognizedCaptcha() async throws -> String {
        try Task.checkCancellation()
        let bytes = imageData
        let code = try await Task.detached(priority: .userInitiated) {
            try CampusCardCaptchaRecognizer().recognize(imageData: bytes).code
        }.value
        try Task.checkCancellation()
        return code
    }

    /// One explicit login using CNN recognition. No automatic password retries or CAS login.
    public func login(account: String, password: String) async throws -> CampusCardClient {
        guard Self.isValidPassword(password) else { throw CampusCardError.invalidCardPassword }
        let candidate: Self
        if try await Self.isClipped(imageData) {
            candidate = try await Self.readableChallenge(session: http.session)
        } else {
            candidate = self
        }
        let code = try await candidate.recognizedCaptcha()
        try Task.checkCancellation()
        return try await candidate.login(account: account, password: password, captcha: code)
    }

    /// A single explicit submission using the campus card password, never the CAS session.
    public func login(account: String, password: String, captcha: String) async throws -> CampusCardClient {
        let user = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = captcha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidPassword(password) else { throw CampusCardError.invalidCardPassword }
        guard !user.isEmpty, !code.isEmpty else { throw CampusCardError.loginFailed }
        let context: CampusCardEncryptionContext = try await http.post("auth/getEncrypt", ["pc": true])
        let credentials = Credentials(codeId: id, code: code, userCode: user, password: password)
        let params = try CampusCardCipher().seal(JSONEncoder().encode(credentials), publicKey: context.publicKey)
        let result: CampusCardSessionSnapshot
        do {
            result = try await http.post("auth/host/pcauth", ["id": context.id, "params": params])
        } catch CampusCardError.rejected {
            throw CampusCardError.loginFailed
        }
        return CampusCardClient(snapshot: result, session: http.session)
    }

    private struct Credentials: Encodable {
        let codeId, code, userCode, password: String
        let mer = 0
    }
}

struct CampusCardEncryptionContext: Decodable { let id, publicKey: String }
