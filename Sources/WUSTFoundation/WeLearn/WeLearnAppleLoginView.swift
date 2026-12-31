#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit
/// 处理 Apple 授权回调并返回学习平台会话的登录视图。
@MainActor
public struct WeLearnAppleLoginView {
    static let passkeyPresentation = #"""
    (() => {
        if (!["https://appleid.apple.com", "https://account.apple.com", "https://idmsa.apple.com"]
                .includes(location.origin)) return;
        const passkey = /^(?:通过通行密钥登录|使用通行密钥登录|透過通行密鑰登入|使用通行密鑰登入|sign in with (?:a )?passkey)$/i;
        const versionNote = /^(?:需要|requires?\s+)\s*iOS\s*\d+.*macOS/i;
        const hide = element => {
            if (element.style.display !== "none") element.style.setProperty("display", "none", "important");
        };
        const update = () => {
            for (const button of document.querySelectorAll("button, [role=button], #swp")) {
                if (!button.matches("#swp, #sign-in-with-passkey") &&
                    !passkey.test(button.textContent.trim()) &&
                    !passkey.test((button.getAttribute("aria-label") || "").trim())) continue;
                hide(button);
                for (const node of [button, button.parentElement]) {
                    const note = node?.nextElementSibling;
                    if (note && !note.querySelector("input,button,a,[role=button]") &&
                        versionNote.test(note.textContent.trim())) hide(note);
                }
            }
        };
        update();
        new MutationObserver(update).observe(document.documentElement,
            {childList: true, subtree: true, characterData: true});
    })();
    """#
    private let completion: @MainActor (Result<WeLearnClient, Error>) -> Void
    /// 通过完成回调接收 Apple 授权后的平台客户端或错误。
    public init(completion: @escaping @MainActor (Result<WeLearnClient, Error>) -> Void) {
        self.completion = completion
    }
    /// 创建负责处理网页导航和完成回调的协调器。
    public func makeCoordinator() -> Coordinator { Coordinator(completion) }
    /// 协调登录网页导航和回调生命周期。
    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private weak var popup: WKWebView?
        private let client = WeLearnClient(appleProtocols: [])
        private var completion: (@MainActor (Result<WeLearnClient, Error>) -> Void)?
        private var task: Task<Void, Never>?
        private var finishing = false
        fileprivate init(_ completion: @escaping @MainActor (Result<WeLearnClient, Error>) -> Void) {
            self.completion = completion
        }
        fileprivate func makeView() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.addUserScript(WKUserScript(
                source: WeLearnAppleLoginView.passkeyPresentation,
                injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient
            ))
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.uiDelegate = self
            view.navigationDelegate = self
            task = Task { [weak view] in
                do {
                    let url = try await client.beginApple()
                    try Task.checkCancellation()
                    view?.load(URLRequest(url: url))
                } catch { finish(.failure(error)) }
            }
            return view
        }
        fileprivate func cancel(_ view: WKWebView) {
            completion = nil
            task?.cancel()
            closePopup()
            view.uiDelegate = nil
            view.navigationDelegate = nil
            view.stopLoading()
        }
        private func finish(_ result: Result<WeLearnClient, Error>) {
            let callback = completion
            completion = nil
            closePopup()
            callback?(result)
        }
        private static let authorizationHosts: Set<String> = [
            "sso.sflep.com", "appleid.apple.com", "account.apple.com", "idmsa.apple.com"
        ]
        private static func isHTTPS(_ url: URL) -> Bool {
            url.scheme == "https" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
        }
        private func allowsPopup(from view: WKWebView, action: WKNavigationAction) -> Bool {
            let origin = action.sourceFrame.securityOrigin
            guard popup == nil, action.targetFrame == nil, action.sourceFrame.isMainFrame,
                  origin.protocol == "https", origin.port == 0 || origin.port == 443,
                  Self.authorizationHosts.contains(origin.host), view.url?.host == origin.host,
                  let url = action.request.url else { return false }
            return url.absoluteString == "about:blank" ||
                (Self.isHTTPS(url) && Self.authorizationHosts.contains(url.host ?? ""))
        }
        /// 为授权请求创建所需的网页弹窗。
        public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                            for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard completion != nil, !finishing, allowsPopup(from: webView, action: action) else { return nil }
            let child = WKWebView(frame: webView.bounds, configuration: configuration)
            child.navigationDelegate = self
            child.uiDelegate = self
            #if os(macOS)
            child.autoresizingMask = [.width, .height]
            #else
            child.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            #endif
            popup = child
            webView.addSubview(child)
            return child
        }
        /// 处理授权弹窗关闭事件，释放关联的网页视图。
        public func webViewDidClose(_ webView: WKWebView) {
            if webView === popup { closePopup() }
        }
        private func closePopup() {
            guard let child = popup else { return }
            popup = nil
            child.navigationDelegate = nil
            child.uiDelegate = nil
            child.stopLoading()
            child.removeFromSuperview()
        }
        /// 判断本次登录页面的导航是否可以继续。
        public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard completion != nil, !finishing,
                  let url = action.request.url else { return decisionHandler(.cancel) }
            guard let frame = action.targetFrame else {
                return decisionHandler(allowsPopup(from: webView, action: action) ? .allow : .cancel)
            }
            if webView === popup && url.absoluteString == "about:blank" { return decisionHandler(.allow) }
            guard frame.isMainFrame else { return decisionHandler(.allow) }
            guard Self.isHTTPS(url) else {
                decisionHandler(.cancel)
                return finish(.failure(WUSTOperation.weLearnLogin.issue(.redirect, "navigation")))
            }
            switch url.host {
            case let host? where Self.authorizationHosts.contains(host):
                decisionHandler(.allow)
            case "welearn.sflep.com" where url.path == "/signin-sflep" && action.request.httpMethod == "GET":
                finishing = true
                decisionHandler(.cancel)
                task = Task {
                    do {
                        let store = webView.configuration.websiteDataStore.httpCookieStore
                        let sso = await store.allCookies().filter(WeLearnSessionSnapshot.Cookie.isSSO)
                        try Task.checkCancellation()
                        try await client.completeApple(url, ssoCookies: sso)
                        try Task.checkCancellation()
                        finish(.success(client))
                    } catch { finish(.failure(error)) }
                }
            default:
                decisionHandler(.cancel)
                finish(.failure(WUSTOperation.weLearnLogin.issue(.redirect, "navigation")))
            }
        }
        /// 处理尚未完成页面加载时发生的导航错误。
        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                            withError error: Error) {
            if !finishing && (error as? URLError)?.code != .cancelled { finish(.failure(error)) }
        }
        /// 处理网页加载过程中发生的错误。
        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if !finishing && (error as? URLError)?.code != .cancelled { finish(.failure(error)) }
        }
    }
}
#if os(macOS)
extension WeLearnAppleLoginView: NSViewRepresentable {
    /// 为当前登录流程建立网页视图并连接导航代理。
    public func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    /// 在界面更新时保留已有网页及其登录进度。
    public func updateNSView(_ view: WKWebView, context: Context) {}
    /// 在视图移除时清理网页登录流程。
    public static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#else
extension WeLearnAppleLoginView: UIViewRepresentable {
    /// 为当前登录流程建立网页视图并连接导航代理。
    public func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    /// 在界面更新时保留已有网页及其登录进度。
    public func updateUIView(_ view: WKWebView, context: Context) {}
    /// 在视图移除时清理网页登录流程。
    public static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#endif
#endif
