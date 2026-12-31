#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit
/// 获取已登录 PTA 客户端的网页视图。
@MainActor
public struct PTALoginView {
    private let completion: @MainActor (Result<PTAClient, Error>) -> Void
    /// 设置网页登录完成时接收 PTA 客户端或错误的回调。
    public init(completion: @escaping @MainActor (Result<PTAClient, Error>) -> Void) {
        self.completion = completion
    }
    /// 创建负责处理网页导航和完成回调的协调器。
    public func makeCoordinator() -> Coordinator { Coordinator(completion) }
    /// 协调登录网页导航和回调生命周期。
    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        private weak var view: WKWebView?
        private var check: Task<Void, Never>?
        private var completion: (@MainActor (Result<PTAClient, Error>) -> Void)?
        fileprivate init(_ completion: @escaping @MainActor (Result<PTAClient, Error>) -> Void) {
            self.completion = completion
        }
        fileprivate func makeView() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.navigationDelegate = self
            self.view = view
            configuration.websiteDataStore.httpCookieStore.add(self)
            let url = URL(string: "https://pintia.cn/auth/login?tab=login&redirect=https%3A%2F%2Fpintia.cn%2Fproblem-sets%2Factive")!
            view.load(URLRequest(url: url))
            return view
        }
        fileprivate func cancel(_ view: WKWebView) {
            completion = nil
            check?.cancel()
            view.configuration.websiteDataStore.httpCookieStore.remove(self)
            view.navigationDelegate = nil
            view.stopLoading()
        }
        /// 判断本次登录页面的导航是否可以继续。
        public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame == false {
                decisionHandler(.allow)
                return
            }
            guard let url = action.request.url, url.scheme == "https", (url.port ?? 443) == 443,
                  ["pintia.cn", "passport.pintia.cn"].contains(url.host ?? "")
            else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        /// 收到网页登录状态变化时重新检查站点会话。
        public func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            validate(cookieStore)
        }
        /// 页面加载完成后核验是否已取得站点会话。
        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            validate(webView.configuration.websiteDataStore.httpCookieStore)
        }
        private func validate(_ store: WKHTTPCookieStore) {
            guard completion != nil else { return }
            check?.cancel()
            check = Task { @MainActor [weak self] in
                let cookies = await store.allCookies()
                guard !Task.isCancelled, !cookies.isEmpty else { return }
                let client = PTAClient(account: nil, cookies: cookies)
                do {
                    try await client.validateSession()
                    if !Task.isCancelled { self?.finish(.success(client)) }
                } catch PTAError.loginRequired {
                } catch {
                    guard !Task.isCancelled, self?.view?.url?.path.hasPrefix("/problem-sets") == true
                    else { return }
                    self?.finish(.failure(error))
                }
            }
        }
        private func finish(_ result: Result<PTAClient, Error>) {
            let callback = completion
            completion = nil
            callback?(result)
        }
        /// 处理尚未完成页面加载时发生的导航错误。
        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                            withError error: Error) {
            if (error as? URLError)?.code != .cancelled { finish(.failure(error)) }
        }
        /// 处理网页加载过程中发生的错误。
        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { finish(.failure(error)) }
        }
    }
}
#if os(macOS)
extension PTALoginView: NSViewRepresentable {
    /// 为当前登录流程建立网页视图并连接导航代理。
    public func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    /// 在界面更新时保留已有网页及其登录进度。
    public func updateNSView(_ view: WKWebView, context: Context) {}
    /// 在视图移除时清理网页登录流程。
    public static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#else
extension PTALoginView: UIViewRepresentable {
    /// 为当前登录流程建立网页视图并连接导航代理。
    public func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    /// 在界面更新时保留已有网页及其登录进度。
    public func updateUIView(_ view: WKWebView, context: Context) {}
    /// 在视图移除时清理网页登录流程。
    public static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#endif
#endif
