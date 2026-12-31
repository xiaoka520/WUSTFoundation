#if canImport(WebKit)
import Foundation
import WebKit

/// 用于完成本科教务网页登录的入口。
@MainActor
public enum UndergraduateWebLogin {
    /// 访问该服务的入口链接。
    public static let entryURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
    /// 当前记录对应的访问地址。
    public static let url = URL(string: "https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F")!

    /// 创建用于教务网页登录的视图。登录完成前保留此实例。
    public static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }

    /// 从已到达教务页面的网页视图接管登录状态，并交给指定账号的客户端校验。
    public static func complete(in webView: WKWebView, using client: WUSTLoginClient) async throws -> WUSTLoginResult {
        do { return try await completeCore(in: webView, using: client) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    static func completeCore(in webView: WKWebView, using client: WUSTLoginClient) async throws -> WUSTLoginResult {
        guard isUndergraduatePage(webView.url) else {
            throw WUSTLoginClientError.notAuthenticated
        }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard isUndergraduatePage(webView.url) else {
            throw WUSTLoginClientError.notAuthenticated
        }
        return try await client.adoptUndergraduateWebSession(cookies)
    }

    private static func isUndergraduatePage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == "bkjx.wust.edu.cn",
              url.port == nil || url.port == 443 else { return false }
        return url.path == "/jsxsd" || url.path.hasPrefix("/jsxsd/")
    }
}
#endif
