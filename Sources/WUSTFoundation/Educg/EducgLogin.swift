import CommonCrypto
import Foundation
import SwiftSoup
/// 希冀请求未能完成登录的原因。
public enum EducgLoginError: Error, LocalizedError, Sendable {
    /// 请填写希冀账号、密码和验证码。
    case incomplete
    /// 请刷新验证码后再试。
    case expired
    /// 希冀登录未通过，请检查独立账号、密码和验证码。
    case rejected
    /// 未能加密希冀密码。
    case encryptionFailed
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .incomplete: "请填写希冀账号、密码和验证码。"
        case .expired: "请刷新验证码后再试。"
        case .rejected: "希冀登录未通过，请检查独立账号、密码和验证码。"
        case .encryptionFailed: "未能加密希冀密码。"
        }
    }
}
/// 先准备账号的验证码，再在同一会话内提交登录。
public actor EducgLogin {
    /// 当前待识别的验证码图像。
    public nonisolated let captchaImage: Data
    /// 当前步骤是否需要验证码。
    public nonisolated var requiresCaptcha: Bool { !captchaImage.isEmpty }
    private let client: EducgClient
    private var form: EducgLoginForm?
    private init(client: EducgClient, form: EducgLoginForm, image: Data) {
        self.client = client
        self.form = form
        captchaImage = image
    }
    /// 为指定账号准备登录页面和验证码，提交时应沿用本实例。
    public static func prepare(account: String) async throws -> EducgLogin {
        do { return try await prepareCore(account: account) }
        catch { throw WUSTOperation.educgLogin.outward(error) }
    }

    static func prepareCore(account: String) async throws -> EducgLogin {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw EducgLoginError.incomplete }
        let client = EducgClient(cookies: [], account: account)
        let (data, response) = try await HTTPTransport().bounded(URLRequest(url: EducgClient.loginURL), limit: HTTPTransport.pageLimit, using: client.session)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { throw EducgError.requestFailed }
        let form = try EducgLoginForm(html: html)
        guard form.requiresCaptcha else {
            return EducgLogin(client: client, form: form, image: Data())
        }
        var request = URLRequest(url: URL(string: "https://course.educg.net/cgjiaoyan")!)
        request.setValue(EducgClient.loginURL.absoluteString, forHTTPHeaderField: "Referer")
        let (image, result) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: client.session)
        guard (result as? HTTPURLResponse)?.statusCode == 200,
              result.mimeType?.hasPrefix("image/") == true, !image.isEmpty
        else { throw EducgError.requestFailed }
        return EducgLogin(client: client, form: form, image: image)
    }
    /// 提交本次登录的密码和验证码，成功后返回已登录客户端。
    public func login(password: String, captchaCode: String) async throws -> EducgClient {
        do { return try await loginCore(password: password, captchaCode: captchaCode) }
        catch { throw WUSTOperation.educgLogin.outward(error) }
    }

    func loginCore(password: String, captchaCode: String) async throws -> EducgClient {
        let code = captchaCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty, !requiresCaptcha || !code.isEmpty else { throw EducgLoginError.incomplete }
        guard let form, let account = client.account else { throw EducgLoginError.expired }
        self.form = nil
        let request = try form.request(account: account, password: password, code: code)
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: client.session)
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
    let requiresCaptcha: Bool
    private let ticket: String
    private let key: [UInt8]
    init(html: String) throws {
        let doc = try SwiftSoup.parse(html)
        let forms = try doc.select("form[name=loginForm]")
        guard forms.count == 1, let form = forms.first(),
              try form.attr("action") == "/login/loginproc.jsp",
              try form.select("input[name=IndexStyle][value=1]").count == 1,
              try form.select("input[name=stid]").count == 1,
              try form.select("input[name=pwd]").count == 1
        else { throw EducgError.invalidPage }
        if try form.select("input[name=captchaCode]").count == 1,
           try form.select("img[src=/cgjiaoyan]").count == 1 {
            requiresCaptcha = true
        } else {
            guard try form.attr("method").lowercased() == "post",
                  try form.attr("onsubmit").contains("cgStuLoginSubmit()"),
                  try form.select("input").count == 3,
                  try form.select("input[name=pwd][type=password]").count == 1,
                  try form.select("button[id=cgstuloginbtn][type=submit]").count == 1,
                  try form.select("img, iframe, canvas, select, textarea").isEmpty
            else { throw EducgError.invalidPage }
            requiresCaptcha = false
        }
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
        guard !requiresCaptcha || !code.isEmpty else { throw EducgLoginError.incomplete }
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
        var fields = [("IndexStyle", "1"), ("stid", account), ("pwd", output.prefix(count).base64EncodedString())]
        if requiresCaptcha { fields.append(("captchaCode", code)) }
        fields.append(("loginTicket", ticket))
        let body = try fields.map { name, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            else { throw EducgError.invalidPage }
            return name + "=" + encoded
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)
        return request
    }
}
