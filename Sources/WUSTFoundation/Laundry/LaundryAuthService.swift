import Foundation
/// 洗衣服务短信登录、凭证核验或会话恢复失败。
public enum LaundryAuthError: Error, Equatable, LocalizedError {
    /// 手机号格式有误。
    case invalidPhoneNumber
    /// 短信验证码须为数字。
    case invalidSMSCode
    /// 设备平台要求在官方登录页完成人机验证，当前短信申请已停止。
    case captchaRequired
    /// 设备平台服务端判定凭据已失效，请重新登录。
    case loginRequired
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 请求未被接受，关联值为服务返回的业务状态码。
    case rejected(Int)
    /// 服务响应无法用于当前操作，关联值说明原因。
    case responseFailure(LaundryResponseFailure)
    /// 设备平台返回的账号与已保存的凭据不一致。
    case accountMismatch
    /// 请在设备平台官方网页完成登录。
    case unexpectedWebOrigin
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidPhoneNumber: "手机号格式有误。"
        case .invalidSMSCode: "短信验证码须为数字。"
        case .captchaRequired: "设备平台要求在官方登录页完成人机验证，当前短信申请已停止。"
        case .loginRequired: "设备平台服务端判定凭据已失效，请重新登录。"
        case .unexpectedStatusCode(let status): "设备平台请求失败（HTTP \(status)）。"
        case .rejected(let code): "设备平台服务端拒绝了请求（业务码 \(code)）。"
        case .responseFailure(let reason): reason.localizedDescription
        case .accountMismatch: "设备平台返回的账号与已保存的凭据不一致。"
        case .unexpectedWebOrigin: "请在设备平台官方网页完成登录。"
        }
    }
}
/// 使用短信验证码登录洗衣服务，或核验已保存凭证。
public struct LaundryAuthService: Sendable {
    private let api: LaundryAPI
    /// 创建短信登录和凭证验证服务，默认由服务管理网络会话。
    public init() {
        api = LaundryAPI(profile: .iosApp)
    }
    /// 使用调用方提供的网络会话，后续请求沿用该会话的配置。
    public init(session: URLSession) {
        api = LaundryAPI(profile: .iosApp, session: session)
    }
    /// 向指定手机号申请本次登录的短信验证码，避免重复调用。
    public func sendSMSCode(to phone: String) async throws {
        do { return try await sendSMSCodeCore(to: phone) }
        catch { throw WUSTOperation.deviceLogin.outward(error) }
    }

    func sendSMSCodeCore(to phone: String) async throws {
        try validatePhone(phone)
        let preflight: Bool? = try await post("common/isNeedCaptcha", fields: ["phone": phone])
        guard let needsCaptcha = preflight else { throw WUSTOperation.deviceLogin.issue(.missing, "captchaRequired") }
        guard !needsCaptcha else { throw LaundryAuthError.captchaRequired }
        let _: EmptyPayload? = try await post("common/sms/sendCode", fields: [
            "phone": phone, "template": "reg",
        ])
    }
    /// 使用同一手机号和收到的短信验证码换取服务凭证。
    public func login(phone: String, smsCode: String) async throws -> LaundryCredential {
        do { return try await loginCore(phone: phone, smsCode: smsCode) }
        catch { throw WUSTOperation.deviceLogin.outward(error) }
    }

    func loginCore(phone: String, smsCode: String) async throws -> LaundryCredential {
        try validatePhone(phone)
        guard !smsCode.isEmpty, smsCode.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LaundryAuthError.invalidSMSCode
        }
        let response: LoginPayload? = try await post("user/reg", fields: [
            "channel": "ios_app", "phone": phone, "verify": smsCode,
        ])
        guard let token = response?.token, !token.isEmpty else { throw WUSTOperation.deviceLogin.issue(.missing, "token") }
        return try await validate(token: token)
    }
    /// 在服务端核验令牌并返回所属账号凭证。
    public func validate(token: String) async throws -> LaundryCredential {
        do { return try await validateCore(token: token) }
        catch { throw WUSTOperation.deviceLogin.outward(error) }
    }

    func validateCore(token: String) async throws -> LaundryCredential {
        let userID = try await fetchUserID(token: token)
        let now = Date()
        return LaundryCredential(userID: userID, firstVerifiedAt: now, lastVerifiedAt: now, token: token)
    }
    /// 使用已保存的凭证重新核验账号，成功后返回更新的凭证。
    public func restore(_ credential: LaundryCredential) async throws -> LaundryCredential {
        do { return try await restoreCore(credential) }
        catch { throw WUSTOperation.deviceLogin.outward(error) }
    }

    func restoreCore(_ credential: LaundryCredential) async throws -> LaundryCredential {
        let userID = try await fetchUserID(token: credential.token)
        guard userID == credential.userID else { throw LaundryAuthError.accountMismatch }
        return LaundryCredential(
            userID: userID, firstVerifiedAt: credential.firstVerifiedAt,
            lastVerifiedAt: Date(), token: credential.token
        )
    }
    private func fetchUserID(token: String) async throws -> String {
        guard !token.isEmpty else { throw LaundryAuthError.loginRequired }
        let response: UserPayload? = try await post("user/info", fields: ["token": token])
        guard let id = response?.id, !id.isEmpty else { throw WUSTOperation.deviceLogin.issue(.missing, "id") }
        return id
    }
    private func validatePhone(_ phone: String) throws {
        guard phone.utf8.count == 11, phone.first == "1", phone.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LaundryAuthError.invalidPhoneNumber
        }
    }
    private func post<Payload: Decodable>(_ path: String, fields: [String: String]) async throws -> Payload? {
        do {
            return try await api.post(path, fields: fields)
        } catch LaundryQueryError.rejected(2) where path == "user/info" {
            throw LaundryAuthError.loginRequired
        } catch LaundryQueryError.rejected(let code) {
            throw LaundryAuthError.rejected(code)
        } catch LaundryQueryError.unexpectedStatusCode(let status) {
            throw LaundryAuthError.unexpectedStatusCode(status)
        } catch LaundryQueryError.responseFailure(let reason) {
            throw LaundryAuthError.responseFailure(reason)
        }
    }
    private struct EmptyPayload: Decodable {
        init(from decoder: Decoder) throws {}
    }
    private struct LoginPayload: Decodable {
        let token: String
    }
    private struct UserPayload: Decodable {
        let id: String
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.laundryID(forKey: .id)
        }
        private enum CodingKeys: String, CodingKey { case id }
    }
}
