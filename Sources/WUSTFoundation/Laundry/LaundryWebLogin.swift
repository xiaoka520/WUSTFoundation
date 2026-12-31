#if canImport(WebKit)
import Foundation
import WebKit
/// 通过网页会话提取并核验洗衣服务凭证。
@MainActor
public enum LaundryWebLogin {
    /// 当前记录对应的访问地址。
    public static let url = URL(string: "https://\(DeviceHosts.laundryWeb)/login")!
    /// 从登录网页提取凭证并通过指定服务校验账号。
    public static func credential(from webView: WKWebView, using service: LaundryAuthService = .init()) async throws -> LaundryCredential {
        do { return try await credentialCore(from: webView, using: service) }
        catch { throw WUSTOperation.deviceLogin.outward(error) }
    }

    static func credentialCore(from webView: WKWebView, using service: LaundryAuthService = .init()) async throws -> LaundryCredential {
        guard webView.url?.scheme == "https", webView.url?.host == url.host,
              webView.url?.port == nil || webView.url?.port == 443 else {
            throw LaundryAuthError.unexpectedWebOrigin
        }
        let result = try await webView.evaluateJavaScript("""
        window.location.origin === "https://\(DeviceHosts.laundryWeb)" ? localStorage.getItem("token") : null
        """)
        guard let token = result as? String, !token.isEmpty else { throw LaundryAuthError.loginRequired }
        return try await service.validate(token: token)
    }
}
#endif
