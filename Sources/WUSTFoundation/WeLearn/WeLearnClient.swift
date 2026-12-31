import Foundation
/// 登录后可能需要图片验证码、短信验证码或已完成验证。
public enum WeLearnLoginStep: Sendable, Equatable {
    /// 需要输入图片验证码。
    case imageRequired
    /// 等待输入短信验证码。
    case smsRequired
    /// 本次登录已通过。
    case authenticated
}
/// 学习平台登录中的输入、验证步骤或服务端拒绝原因。
public enum WeLearnLoginError: LocalizedError, Equatable, Sendable {
    /// 请检查外教社邮箱或手机号、密码和验证码。
    case invalidInput
    /// WE Learn 正在处理上一次请求。
    case busy
    /// 验证步骤已失效，请重新登录。
    case invalidStep
    /// 未能确认 WE Learn 登录状态，请重新登录。
    case sessionNotConfirmed
    /// 请求未被接受，关联值为服务返回的业务状态码。
    case rejected(Int)
    /// 响应状态码不符合接口约定。
    case httpStatus(Int)
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidInput: "请检查外教社邮箱或手机号、密码和验证码。"
        case .busy: "WE Learn 正在处理上一次请求。"
        case .invalidStep: "验证步骤已失效，请重新登录。"
        case .sessionNotConfirmed: "未能确认 WE Learn 登录状态，请重新登录。"
        case .rejected(let code): "外教社未接受本次请求，请检查登录信息（\(code)）。"
        case .httpStatus(let status): "WE Learn 请求失败（HTTP \(status)）。"
        }
    }
}
/// 管理 WE Learn 登录步骤、会话恢复和待办查询。
public actor WeLearnClient {
    /// 当前流程使用的账号，禁止写入日志。
    public nonisolated let account: String
    private static let sso = URL(string: "https://sso.sflep.com/idsvr/")!
    private static let confirm = URL(string: "https://welearn.sflep.com/User/loginconfirm.aspx")!
    private static let start = URL(string: "https://welearn.sflep.com/user/prelogin.aspx?loginret=https%3A%2F%2Fwelearn.sflep.com%2FUser%2Floginconfirm.aspx")!
    private let session: URLSession
    private var appleState: String?
    private var authenticated = false
    private var busy = false
    private var returnURL: String?
    private var imageSign: String?
    private var smsToken: String?
    private var failures = 0
    private var needsImage = false
    /// 为指定账号创建登录流程，后续验证应继续使用同一实例。
    public init(account: String) throws {
        do { try self.init(account: account, protocols: []) }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }
    init(account: String, protocols: [AnyClass]) throws {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw WeLearnLoginError.invalidInput }
        self.init(loginName: account, protocols: protocols)
    }
    init(appleProtocols: [AnyClass] = []) {
        self.init(loginName: "", protocols: appleProtocols)
    }
    private init(loginName: String, protocols: [AnyClass]) {
        self.account = loginName
        let config = URLSessionConfiguration.ephemeral
        if !protocols.isEmpty { config.protocolClasses = protocols }
        config.urlCredentialStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: WeLearnRedirectPolicy(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    private func begin() throws {
        try Task.checkCancellation()
        guard !busy else { throw WeLearnLoginError.busy }
        busy = true
    }
    /// 清除当前登录会话，后续访问需恢复或重新认证。
    public func clearSession() async throws {
        do { return try await clearSessionCore() }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func clearSessionCore() async throws {
        try begin()
        defer { busy = false }
        await reset()
        failures = 0
    }
    private func reset() async {
        authenticated = false
        appleState = nil
        returnURL = nil
        imageSign = nil
        smsToken = nil
        needsImage = false
        await session.reset()
    }
    /// 提交密码和可选的图片验证码，根据返回步骤继续认证。
    public func login(password: String, imageCode: String? = nil) async throws -> WeLearnLoginStep {
        do { return try await loginCore(password: password, imageCode: imageCode) }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func loginCore(password: String, imageCode: String? = nil) async throws -> WeLearnLoginStep {
        try begin()
        defer { busy = false }
        guard !account.isEmpty, password.utf16.count >= 6 else { throw WeLearnLoginError.invalidInput }
        var fields = ["account": account]
        if let imageCode {
            guard let imageSign, returnURL != nil else { throw WeLearnLoginError.invalidStep }
            guard imageCode.range(of: "^[a-zA-Z0-9]{4}$", options: .regularExpression) != nil else {
                throw WeLearnLoginError.invalidInput
            }
            fields["icode"] = imageCode
            fields["sign"] = imageSign
            self.imageSign = nil
        } else if needsImage {
            return .imageRequired
        } else {
            await reset()
            returnURL = try await prepare()
        }
        let encoded = Self.encode(password, milliseconds: Int64(Date().timeIntervalSince1970 * 1000))
        fields["pwd"] = encoded.password
        fields["ts"] = String(encoded.timestamp)
        fields["rturl"] = returnURL
        let reply = try await post("login", fields)
        if reply.code != 0 {
            failures += 1
            if reply.code == 100 || failures >= 3 || imageCode != nil {
                needsImage = true
                return .imageRequired
            }
            returnURL = nil
            throw WeLearnLoginError.rejected(reply.code)
        }
        needsImage = false
        failures = 0
        return try await finish(reply)
    }
    /// 获取当前登录步骤需要用户识别的图片验证码。
    public func loadCaptcha() async throws -> Data {
        do { return try await loadCaptchaCore() }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func loadCaptchaCore() async throws -> Data {
        try begin()
        defer { busy = false }
        guard needsImage, returnURL != nil, smsToken == nil else { throw WeLearnLoginError.invalidStep }
        imageSign = nil
        var url = URLComponents(string: "https://sso.sflep.com/captcha")!
        url.percentEncodedQuery = Self.form(["info": account, "c": "sso", "s": "l"])
        guard let endpoint = url.url else { throw WeLearnLoginError.invalidInput }
        let (data, _) = try await request(URLRequest(url: endpoint))
        struct Captcha: Decodable { let image, sign: String }
        let value = try WUSTOperation.weLearnLogin.decode(Captcha.self, from: data)
        guard !value.sign.isEmpty, value.image.hasPrefix("data:image/"),
              let payload = value.image.components(separatedBy: ";base64,").last,
              let bytes = Data(base64Encoded: payload), !bytes.isEmpty else {
            throw WUSTOperation.weLearnLogin.issue(.business(.invalidImage), "image")
        }
        imageSign = value.sign
        return bytes
    }
    /// 在需要短信验证的步骤申请验证码。
    public func sendSMS() async throws {
        do { return try await sendSMSCore() }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func sendSMSCore() async throws {
        try begin()
        defer { busy = false }
        guard let smsToken else { throw WeLearnLoginError.invalidStep }
        let result = try await post("LoginVerifyCode/Produce", ["account": account, "token": smsToken])
        guard result.code == 0 else { throw WeLearnLoginError.rejected(result.code) }
    }
    /// 提交本次短信验证码，返回当前的登录步骤。
    public func verifySMS(code: String) async throws -> WeLearnLoginStep {
        do { return try await verifySMSCore(code: code) }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func verifySMSCore(code: String) async throws -> WeLearnLoginStep {
        try begin()
        defer { busy = false }
        guard let smsToken else { throw WeLearnLoginError.invalidStep }
        guard !code.isEmpty else { throw WeLearnLoginError.invalidInput }
        let result = try await post("LoginVerifyCode/Consume", [
            "account": account, "token": smsToken, "vcode": code
        ])
        guard result.code == 0 else { throw WeLearnLoginError.rejected(result.code) }
        return try await finish(result)
    }
    /// 读取未完成任务。无截止时间与时间解析失败分别处理。
    /// 新调用请使用 fetchCourseTasks。
    public func pendingTasks() async throws -> [WeLearnPendingTask] {
        do { return try await fetchCourseTasks() }
        catch { throw WUSTOperation.weLearnTasks.outward(error) }
    }

    func pendingTasksCore() async throws -> [WeLearnPendingTask] {
        try begin()
        defer { busy = false }
        do {
            return try await WeLearnPendingTask.fetch(using: session)
        } catch {
            switch error {
            case WeLearnLoginError.sessionNotConfirmed, WeLearnTaskError.rejected:
                guard try await !confirmed() else {
                    if error as? WeLearnLoginError == .sessionNotConfirmed { throw WUSTOperation.weLearnTasks.issue(.inconsistent, "session") }
                    throw error
                }
            case let failure as WUSTFailure where failure.code == .unexpectedContent && failure.fieldPath == ["ajax"]:
                guard try await !confirmed() else { throw failure }
            default: throw error
            }
        }
        guard try await renewViaSSO() else { throw WeLearnLoginError.sessionNotConfirmed }
        do {
            return try await WeLearnPendingTask.fetch(using: session)
        } catch WeLearnLoginError.sessionNotConfirmed {
            throw WUSTOperation.weLearnTasks.issue(.inconsistent, "renewal")
        }
    }
    /// 检查当前站点会话是否仍然可用，网络失败会抛出错误。
    public func isLoggedIn() async throws -> Bool {
        do { return try await isLoggedInCore() }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func isLoggedInCore() async throws -> Bool {
        try begin()
        defer { busy = false }
        return try await confirmed()
    }
    /// 导出当前账号的会话快照，应隔离保存并避免将内容写入日志。
    public func sessionSnapshot() throws -> WeLearnSessionSnapshot {
        do { return try sessionSnapshotCore() }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    func sessionSnapshotCore() throws -> WeLearnSessionSnapshot {
        try begin()
        defer { busy = false }
        guard authenticated else { throw WeLearnLoginError.invalidStep }
        let cookies = (session.configuration.httpCookieStorage?.cookies ?? [])
            .compactMap(WeLearnSessionSnapshot.Cookie.init)
        guard !cookies.isEmpty else { throw WUSTOperation.weLearnLogin.issue(.missing, "cookies") }
        return WeLearnSessionSnapshot(account: account, cookies: cookies)
    }
    /// 验证已有快照并恢复客户端，返回空值时需重新登录。
    public static func restoreSession(_ snapshot: WeLearnSessionSnapshot) async throws -> WeLearnClient? {
        do { return try await restoreSessionCore(snapshot) }
        catch { throw WUSTOperation.weLearnLogin.outward(error) }
    }

    static func restoreSessionCore(_ snapshot: WeLearnSessionSnapshot) async throws -> WeLearnClient? {
        try await restoreSession(snapshot, protocols: [])
    }
    static func restoreSession(_ snapshot: WeLearnSessionSnapshot, protocols: [AnyClass]) async throws -> WeLearnClient? {
        let candidate = WeLearnClient(loginName: snapshot.account, protocols: protocols)
        return try await candidate.adopt(snapshot) ? candidate : nil
    }
    private func adopt(_ snapshot: WeLearnSessionSnapshot) async throws -> Bool {
        try Task.checkCancellation()
        let now = Date()
        let cookies = snapshot.cookies.compactMap { $0.makeCookie(now: now) }
        guard !cookies.isEmpty else { return false }
        guard let storage = session.configuration.httpCookieStorage else { throw WUSTOperation.weLearnLogin.issue(.business(.storageUnavailable), "cookies") }
        for cookie in cookies { storage.setCookie(cookie) }
        if try await confirmed() { return true }
        return try await renewViaSSO()
    }
    private func renewViaSSO() async throws -> Bool {
        try Task.checkCancellation()
        guard let storage = session.configuration.httpCookieStorage else { throw WUSTOperation.weLearnLogin.issue(.business(.storageUnavailable), "cookies") }
        let cookies = storage.cookies ?? []
        guard cookies.contains(where: WeLearnSessionSnapshot.Cookie.isSSO) else { return false }
        for cookie in cookies where !WeLearnSessionSnapshot.Cookie.isSSO(cookie) {
            storage.deleteCookie(cookie)
        }
        let (_, response) = try await request(URLRequest(url: Self.start))
        guard let url = response.url, Self.allowed(url) else { throw WUSTOperation.weLearnLogin.issue(.redirect, "responseURL") }
        if url.host == Self.sso.host {
            guard ["/idsvr/transfer.html", "/idsvr/login.html"].contains(url.path.lowercased()) else {
                throw WUSTOperation.weLearnLogin.issue(.redirect, "loginURL")
            }
            return false
        }
        return try await confirmed()
    }
    private func confirmed() async throws -> Bool {
        let (data, response) = try await HTTPTransport().bounded(URLRequest(url: Self.confirm), limit: 1_000_000, using: session)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw WUSTOperation.weLearnLogin.issue(.unexpectedContent, "http") }
        if Self.requiresLogin(http) {
            authenticated = false
            return false
        }
        guard http.statusCode == 200 else { throw WeLearnLoginError.httpStatus(http.statusCode) }
        try ParsingDiagnostics.inspectPage(data)
        let body = String(decoding: data, as: UTF8.self)
        guard body.contains(".login_success(") else { throw WUSTOperation.weLearnLogin.issue(.unexpectedContent, "loginConfirmation") }
        authenticated = true
        return true
    }
    static func requiresLogin(_ http: HTTPURLResponse) -> Bool {
        if http.statusCode == 401 { return true }
        guard [301, 302, 303, 307, 308].contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let url = URL(string: location, relativeTo: http.url)?.absoluteURL,
              allowed(url) else { return false }
        return url.host == sso.host || ["/user/prelogin.aspx", "/user/login.aspx"].contains(url.path.lowercased())
    }
    private func prepare() async throws -> String {
        let (_, response) = try await request(URLRequest(url: Self.start))
        guard let url = response.url, url.host == Self.sso.host,
              ["/idsvr/transfer.html", "/idsvr/login.html"].contains(url.path),
              let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "returnUrl" })?.value,
              let callback = URLComponents(string: target), callback.host == nil, callback.scheme == nil,
              callback.path == "/connect/authorize/callback",
              let items = callback.queryItems,
              items.filter({ $0.name == "client_id" }).map(\.value) == ["welearn_web"],
              items.filter({ $0.name == "redirect_uri" }).map(\.value) == ["https://welearn.sflep.com/signin-sflep"],
              items.contains(where: { $0.name == "state" && $0.value?.isEmpty == false }) else {
            throw WUSTOperation.weLearnLogin.issue(.missing, "state")
        }
        return target
    }
    func beginApple() async throws -> URL {
        try begin()
        defer { busy = false }
        guard account.isEmpty else { throw WeLearnLoginError.invalidStep }
        await reset()
        let target = try await prepare()
        let states = URLComponents(string: target)?.queryItems?.filter { $0.name == "state" }
        guard states?.count == 1, let state = states?.first?.value,
              let url = URL(string: "https://sso.sflep.com/idsvr/external/challenge?" +
                            Self.form(["scheme": "Apple", "rturl": target])) else {
            throw WUSTOperation.weLearnLogin.issue(.format, "returnURL")
        }
        appleState = state
        return url
    }
    func completeApple(_ url: URL, ssoCookies: [HTTPCookie] = []) async throws {
        try begin()
        defer { busy = false }
        guard let state = appleState else { throw WeLearnLoginError.invalidStep }
        appleState = nil
        guard Self.allowed(url), url.host == Self.confirm.host, url.path == "/signin-sflep",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              items.filter({ $0.name == "code" }).count == 1,
              items.contains(where: { $0.name == "code" && $0.value?.isEmpty == false }),
              !items.contains(where: { $0.name == "error" }) else {
            throw WUSTOperation.weLearnLogin.issue(.redirect, "callback")
        }
        _ = try await request(URLRequest(url: url))
        guard try await confirmed() else { throw WeLearnLoginError.sessionNotConfirmed }
        for cookie in ssoCookies where WeLearnSessionSnapshot.Cookie.isSSO(cookie) {
            session.configuration.httpCookieStorage?.setCookie(cookie)
        }
    }
    private struct Reply: Decodable {
        struct Check: Decodable { let vcToken: String? }
        let code: Int
        let extraCheck: Check?
        let data: String?
        enum CodingKeys: CodingKey { case code, extraCheck, data }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            code = try values.decode(FlexibleInteger.self, forKey: .code).value
            extraCheck = try values.decodeIfPresent(Check.self, forKey: .extraCheck)
            // A successful sign-in must carry a callback unless a further challenge was issued.
            if code == 0, extraCheck?.vcToken == nil {
                data = try values.decode(String.self, forKey: .data)
            } else { data = nil }
        }
        init(sent: Int) {
            code = sent
            data = nil
            extraCheck = nil
        }
    }
    private func post(_ path: String, _ fields: [String: String]) async throws -> Reply {
        var req = URLRequest(url: Self.sso.appendingPathComponent("account/" + path))
        req.httpMethod = "POST"
        req.httpBody = Data(Self.form(fields).utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("https://sso.sflep.com", forHTTPHeaderField: "Origin")
        req.setValue("https://sso.sflep.com/idsvr/login.html", forHTTPHeaderField: "Referer")
        let (data, _) = try await request(req)
        if path == "LoginVerifyCode/Produce" {
            struct Receipt: Decodable { let code: Int; let data: Bool? }
            let receipt = try WUSTOperation.weLearnLogin.decode(Receipt.self, from: data)
            guard receipt.code != 0 || receipt.data == true else { throw WUSTFailureReason.authentication(.sendFailed) }
            return Reply(sent: receipt.code)
        }
        return try WUSTOperation.weLearnLogin.decode(Reply.self, from: data)
    }
    private func finish(_ reply: Reply) async throws -> WeLearnLoginStep {
        if let token = reply.extraCheck?.vcToken, !token.isEmpty {
            smsToken = token
            return .smsRequired
        }
        smsToken = nil
        let expected = returnURL.flatMap { URLComponents(string: $0)?.queryItems }
        returnURL = nil
        guard let path = reply.data, !path.isEmpty,
              let url = URL(string: path.hasPrefix("/connect/") ? "/idsvr" + path : path,
                            relativeTo: Self.sso)?.absoluteURL,
              Self.allowed(url), url.host == Self.sso.host,
              url.path == "/idsvr/connect/authorize/callback",
              let expected, URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == expected else {
            throw WUSTOperation.weLearnLogin.issue(.redirect, "callback")
        }
        _ = try await request(URLRequest(url: url))
        guard try await confirmed() else { throw WeLearnLoginError.sessionNotConfirmed }
        return .authenticated
    }
    private func request(_ initial: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var current = initial
        for _ in 0..<10 {
            let (data, response) = try await HTTPTransport().bounded(current, limit: 4_000_000, using: session)
            guard let http = response as? HTTPURLResponse else { throw WUSTOperation.weLearnLogin.issue(.unexpectedContent, "http") }
            if http.statusCode == 200 {
                try ParsingDiagnostics.inspectPage(data)
                return (data, http)
            }
            guard current.httpMethod == "GET", [301, 302, 303, 307, 308].contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: current.url)?.absoluteURL,
                  Self.allowed(next) else { throw WeLearnLoginError.httpStatus(http.statusCode) }
            current = URLRequest(url: next)
        }
        throw WUSTOperation.weLearnLogin.issue(.redirect, "redirectLimit")
    }
    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
            && (url.host == sso.host || url.host == confirm.host)
    }
    static func form(_ fields: [String: String]) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
        }.joined(separator: "&")
    }
    static func encode(_ password: String, milliseconds: Int64) -> (password: String, timestamp: Int64) {
        let checksum = password.utf8.reduce(UInt8(truncatingIfNeeded: milliseconds >> 16), ^)
        let timestamp = milliseconds / 100 * 100 + Int64(checksum % 100)
        let hex = password.utf8.map { String(format: "%02x", $0) }.joined()
        return (Data("\(timestamp)*\(hex)".utf8).base64EncodedString(), timestamp)
    }
}
private final class WeLearnRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
