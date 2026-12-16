#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit

/// Present the official student form. Credentials and the challenge stay in WebKit.
@MainActor
public struct EducgLoginView {
    private let completion: @MainActor (Result<EducgClient, Error>) -> Void

    public init(completion: @escaping @MainActor (Result<EducgClient, Error>) -> Void) {
        self.completion = completion
    }

    public func makeCoordinator() -> Coordinator { Coordinator(completion) }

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

        public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url.map(EducgClient.allowed) == true ? .allow : .cancel)
        }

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

        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                            withError error: Error) {
            if (error as? URLError)?.code != .cancelled { finish(.failure(error)) }
        }

        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { finish(.failure(error)) }
        }
    }
}

#if os(macOS)
extension EducgLoginView: NSViewRepresentable {
    public func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    public func updateNSView(_ view: WKWebView, context: Context) {}
    public static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#else
extension EducgLoginView: UIViewRepresentable {
    public func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    public func updateUIView(_ view: WKWebView, context: Context) {}
    public static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#endif
#endif
