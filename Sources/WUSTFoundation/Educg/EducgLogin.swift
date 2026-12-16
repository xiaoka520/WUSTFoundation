import CommonCrypto
import Foundation
import SwiftSoup

public enum EducgLoginError: Error, LocalizedError, Sendable {
    case incomplete, expired, rejected, encryptionFailed

    public var errorDescription: String? {
        switch self {
        case .incomplete: "请填写希冀账号、密码和验证码。"
        case .expired: "请刷新验证码后再试。"
        case .rejected: "希冀登录未通过，请检查独立账号、密码和验证码。"
        case .encryptionFailed: "未能加密希冀密码。"
        }
    }
}

/// Each challenge owns an isolated session and may be submitted only once.
public actor EducgLogin {
    public nonisolated let captchaImage: Data
    private let client: EducgClient
    private var form: EducgLoginForm?

    private init(client: EducgClient, form: EducgLoginForm, image: Data) {
        self.client = client
        self.form = form
        captchaImage = image
    }

    /// Call again to refresh the image. Never reuse a different challenge's code.
    public static func prepare(account: String) async throws -> EducgLogin {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw EducgLoginError.incomplete }
        let client = EducgClient(cookies: [], account: account)
        let (data, response) = try await client.session.data(from: EducgClient.loginURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { throw EducgError.requestFailed }
        let form = try EducgLoginForm(html: html)
        var request = URLRequest(url: URL(string: "https://course.educg.net/cgjiaoyan")!)
        request.setValue(EducgClient.loginURL.absoluteString, forHTTPHeaderField: "Referer")
        let (image, result) = try await client.session.data(for: request)
        guard (result as? HTTPURLResponse)?.statusCode == 200,
              result.mimeType?.hasPrefix("image/") == true, !image.isEmpty
        else { throw EducgError.requestFailed }
        return EducgLogin(client: client, form: form, image: image)
    }

    public func login(password: String, captchaCode: String) async throws -> EducgClient {
        let code = captchaCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty, !code.isEmpty else { throw EducgLoginError.incomplete }
        guard let form, let account = client.account else { throw EducgLoginError.expired }
        self.form = nil
        let request = try form.request(account: account, password: password, code: code)
        let (data, response) = try await client.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw EducgError.requestFailed }
        if http.statusCode == 401 || http.url?.path == EducgClient.loginURL.path {
            throw EducgLoginError.rejected
        }
        guard http.statusCode == 200 else { throw EducgError.requestFailed }
        if let html = String(data: data, encoding: .utf8),
           try SwiftSoup.parse(html).select("form[name=loginForm]").first() != nil {
            throw EducgLoginError.rejected
        }
        do { try await client.validateSession() }
        catch EducgError.loginRequired { throw EducgLoginError.rejected }
        return client
    }
}

struct EducgLoginForm: Sendable {
    private let ticket: String
    private let key: [UInt8]

    init(html: String) throws {
        let doc = try SwiftSoup.parse(html)
        guard let form = try doc.select("form[name=loginForm][action=/login/loginproc.jsp]").first(),
              try form.select("input[name=IndexStyle][value=1], input[name=stid], input[name=pwd], input[name=captchaCode], img[src=/cgjiaoyan]").count == 5
        else { throw EducgError.invalidPage }
        func field(_ name: String) throws -> String {
            let pattern = #"window\."# + name + #"\s*=\s*["']([^"'\s]+)["']"#
            guard let match = try NSRegularExpression(pattern: pattern)
                .firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { throw EducgError.invalidPage }
            return String(html[range])
        }
        ticket = try field("CG_LOGIN_TICKET")
        let hex = Array(try field("CG_LOGIN_KEY").utf8)
        guard hex.count == 32 else { throw EducgError.invalidPage }
        key = try stride(from: 0, to: hex.count, by: 2).map { i in
            guard let byte = UInt8(String(decoding: hex[i...i+1], as: UTF8.self), radix: 16)
            else { throw EducgError.invalidPage }
            return byte
        }
    }

    func request(account: String, password: String, code: String) throws -> URLRequest {
        // Match the official loginencodev2.js form submission.
        let input = Data(password.utf8)
        var output = Data(count: input.count + kCCBlockSizeAES128)
        var count = 0
        let status = key.withUnsafeBytes { key in
            input.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { buffer in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding), key.baseAddress, key.count,
                            nil, input.baseAddress, input.count, buffer.baseAddress, buffer.count, &count)
                }
            }
        }
        guard status == kCCSuccess else { throw EducgLoginError.encryptionFailed }
        var request = URLRequest(url: URL(string: "https://course.educg.net/login/loginproc.jsp")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://course.educg.net", forHTTPHeaderField: "Origin")
        request.setValue(EducgClient.loginURL.absoluteString, forHTTPHeaderField: "Referer")
        let fields = [("IndexStyle", "1"), ("stid", account), ("pwd", output.prefix(count).base64EncodedString()),
                      ("captchaCode", code), ("loginTicket", ticket)]
        let body = try fields.map { name, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            else { throw EducgError.invalidPage }
            return name + "=" + encoded
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)
        return request
    }
}
