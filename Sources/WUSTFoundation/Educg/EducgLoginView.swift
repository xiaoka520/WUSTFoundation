#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit
/// 完成希冀网页认证并通过回调返回客户端的视图。
@MainActor
public struct EducgLoginView {
    private let completion: @MainActor (Result<EducgClient, Error>) -> Void
    /// 指定接收网页登录结果的回调，成功时返回希冀客户端。
    public init(completion: @escaping @MainActor (Result<EducgClient, Error>) -> Void) {
        self.completion = completion
    }
    /// 创建负责处理网页导航和完成回调的协调器。
    public func makeCoordinator() -> Coordinator { Coordinator(completion) }
    /// 协调登录网页导航和回调生命周期。
    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate {
        private var completion: (@MainActor (Result<EducgClient, Error>) -> Void)?
        fileprivate init(_ completion: @escaping @MainActor (Result<EducgClient, Error>) -> Void) {
            self.completion = completion
        }
        fileprivate func makeView() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.navigationDelegate = self
            view.load(URLRequest(url: EducgClient.loginURL))
            return view
        }
        fileprivate func cancel(_ view: WKWebView) {
            completion = nil
            view.navigationDelegate = nil
            view.stopLoading()
        }
        /// 判断本次登录页面的导航是否可以继续。
        public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url.map(EducgClient.allowed) == true ? .allow : .cancel)
        }
        /// 页面加载完成后核验是否已取得站点会话。
        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url, EducgClient.allowed(url), url.path == EducgClient.homeURL.path,
                  completion != nil else { return }
            Task { @MainActor in
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard completion != nil, webView.url == url else { return }
                let client = EducgClient(cookies: cookies)
                do {
                    try await client.validateSession()
                    finish(.success(client))
                } catch { finish(.failure(error)) }
            }
        }
        private func finish(_ result: Result<EducgClient, Error>) {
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
extension EducgLoginView: NSViewRepresentable {
    /// 为当前登录流程建立网页视图并连接导航代理。
    public func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    /// 在界面更新时保留已有网页及其登录进度。
    public func updateNSView(_ view: WKWebView, context: Context) {}
    /// 在视图移除时清理网页登录流程。
    public static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#else
extension EducgLoginView: UIViewRepresentable {
    /// 为当前登录流程建立网页视图并连接导航代理。
    public func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    /// 在界面更新时保留已有网页及其登录进度。
    public func updateUIView(_ view: WKWebView, context: Context) {}
    /// 在视图移除时清理网页登录流程。
    public static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#endif
#endif
