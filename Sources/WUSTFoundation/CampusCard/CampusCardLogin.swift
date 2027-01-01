import Foundation
import ImageIO

/// Fetch a new challenge after any failed attempt. No automatic retries or token renewal.
public struct CampusCardLogin: Sendable {
    /// 原始图像字节。
    public let imageData: Data
    private let id: String
    private let http: CampusCardHTTP

    /// Keep the leading zeroes of a typed or pasted campus card PIN.
    public static func passwordInput(_ text: String) -> String {
        String(text.lazy.filter { "0123456789".contains($0) }.prefix(6))
    }

    /// 仅检查密码的本地格式，不能判断服务端是否接受。
    public static func isValidPassword(_ password: String) -> Bool {
        password.utf8.count == 6 && password.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// 获取本次登录的验证码挑战，后续校验应使用同一次挑战。
    public static func challenge() async throws -> Self {
        do { return try await challengeCore() }
        catch { throw WUSTOperation.cardLogin.outward(error) }
    }

    static func challengeCore() async throws -> Self {
        try await challenge(session: URLSession(configuration: .ephemeral))
    }

    static func challenge(session: URLSession) async throws -> Self {
        try Task.checkCancellation()
        let http = CampusCardHTTP(session: session)
        let id = String(UUID().uuidString.prefix(8))
        let data: Data
        do { data = try await http.send("home/imgCode?id=\(id)") }
        catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw WUSTOperation.cardLogin.issue(.business(.invalidImage), "captcha") }
        return Self(imageData: data, id: id, http: http)
    }

    #if !os(watchOS)
    /// Recognize only this challenge. No credentials are submitted by recognition.
    public func recognizedCaptcha() async throws -> String {
        do { return try await recognizedCaptchaCore() }
        catch { throw WUSTOperation.cardLogin.outward(error) }
    }

    func recognizedCaptchaCore() async throws -> String {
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
        do { return try await loginCore(account: account, password: password) }
        catch { throw WUSTOperation.cardLogin.outward(error) }
    }

    func loginCore(account: String, password: String) async throws -> CampusCardClient {
        guard Self.isValidPassword(password) else { throw CampusCardError.invalidCardPassword }
        let code = try await recognizedCaptcha()
        try Task.checkCancellation()
        return try await login(account: account, password: password, captcha: code)
    }

    #endif

    /// A single explicit submission using the campus card password, never the CAS session.
    public func login(account: String, password: String, captcha: String) async throws -> CampusCardClient {
        do { return try await loginCore(account: account, password: password, captcha: captcha) }
        catch { throw WUSTOperation.cardLogin.outward(error) }
    }

    func loginCore(account: String, password: String, captcha: String) async throws -> CampusCardClient {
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
