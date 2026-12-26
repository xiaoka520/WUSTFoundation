import Foundation
import ImageIO

/// Fetch a new challenge after any failed attempt. No automatic retries or token renewal.
public struct CampusCardLogin: Sendable {
    public let imageData: Data
    private let id: String
    private let http: CampusCardHTTP

    public static func challenge() async throws -> Self {
        try await challenge(session: URLSession(configuration: .ephemeral))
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
        let code = try await recognizedCaptcha()
        try Task.checkCancellation()
        return try await login(account: account, password: password, captcha: code)
    }

    /// A single explicit submission using the campus card password, never the CAS session.
    public func login(account: String, password: String, captcha: String) async throws -> CampusCardClient {
        let user = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = captcha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty, !code.isEmpty else { throw CampusCardError.loginFailed }
        let context: EncryptionContext = try await http.post("auth/getEncrypt", ["pc": true])
        let credentials = Credentials(codeId: id, code: code, userCode: user, password: password)
        let params = try CampusCardCipher().seal(JSONEncoder().encode(credentials), publicKey: context.publicKey)
        let result: Session
        do {
            result = try await http.post("auth/host/pcauth", ["id": context.id, "params": params])
        } catch CampusCardError.rejected {
            throw CampusCardError.loginFailed
        }
        guard !result.accessToken.isEmpty, result.accessToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw CampusCardError.invalidResponse
        }
        return CampusCardClient(token: result.accessToken, session: http.session)
    }

    private struct EncryptionContext: Decodable { let id, publicKey: String }
    private struct Credentials: Encodable {
        let codeId, code, userCode, password: String
        let mer = 0
    }
    private struct Session: Decodable { let accessToken: String }
}
