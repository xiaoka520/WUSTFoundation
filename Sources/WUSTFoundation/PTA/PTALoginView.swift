#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit

/// Present the official PTA form. Credentials and the challenge stay in WebKit.
@MainActor
public struct PTALoginView {
    private let completion: @MainActor (Result<PTAClient, Error>) -> Void

    public init(completion: @escaping @MainActor (Result<PTAClient, Error>) -> Void) {
        self.completion = completion
    }

    public func makeCoordinator() -> Coordinator { Coordinator(completion) }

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

        public func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            validate(cookieStore)
        }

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
                    // The sign-in page can set cookies before authentication.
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
extension PTALoginView: NSViewRepresentable {
    public func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    public func updateNSView(_ view: WKWebView, context: Context) {}
    public static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#else
extension PTALoginView: UIViewRepresentable {
    public func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    public func updateUIView(_ view: WKWebView, context: Context) {}
    public static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.cancel(view) }
}
#endif
#endif
