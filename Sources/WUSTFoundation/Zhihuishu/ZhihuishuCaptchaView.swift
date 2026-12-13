#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit

/// Hosts only the official, user-operated challenge. Does not receive account/password values.
@MainActor
public struct ZhihuishuCaptchaView: View {
    private let onVerified: @MainActor (ZhihuishuCaptchaResult) -> Void
    private let onCancel: @MainActor () -> Void
    @State private var failure = false
    public init(onVerified: @escaping @MainActor (ZhihuishuCaptchaResult) -> Void,
                onCancel: @escaping @MainActor () -> Void) {
        self.onVerified = onVerified; self.onCancel = onCancel
    }
    public var body: some View {
        VStack {
            Text("智慧树安全验证").font(.headline)
            CaptchaWebContainer(onVerified: onVerified, onFailure: { failure = true })
                .frame(minWidth: 300, idealWidth: 420, minHeight: 340)
            if failure { Text("验证尚未完成，请按组件提示重试，或取消后重新打开。").foregroundStyle(.secondary) }
            Button("取消", action: onCancel)
        }.padding()
    }
}

@MainActor
private struct CaptchaWebContainer {
    let onVerified: @MainActor (ZhihuishuCaptchaResult) -> Void
    let onFailure: @MainActor () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onVerified: onVerified, onFailure: onFailure) }
    func makeView(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(coordinator, name: "wustZhihuishuCaptcha")
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = ZhihuishuClient.userAgent
        view.navigationDelegate = coordinator
        coordinator.view = view
        view.loadHTMLString(ZhihuishuCaptchaPage.html(nonce: coordinator.nonce), baseURL: ZhihuishuClient.loginURL)
        return view
    }
    static func dispose(_ view: WKWebView) {
        view.stopLoading()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "wustZhihuishuCaptcha")
    }
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let nonce = UUID().uuidString
        weak var view: WKWebView?
        let onVerified: @MainActor (ZhihuishuCaptchaResult) -> Void
        let onFailure: @MainActor () -> Void
        private var delivered = false
        init(onVerified: @escaping @MainActor (ZhihuishuCaptchaResult) -> Void,
             onFailure: @escaping @MainActor () -> Void) { self.onVerified = onVerified; self.onFailure = onFailure }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !delivered, message.webView === view, message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.protocol == "https",
                  message.frameInfo.securityOrigin.host == "login.zhihuishu.com",
                  [0,443].contains(message.frameInfo.securityOrigin.port),
                  let body = message.body as? [String: String], body["nonce"] == nonce else { return }
            if body["kind"] == "error" { onFailure(); return }
            guard body["kind"] == "verified", let value = body["validation"],
                  !value.isEmpty, value.utf8.count < 32_768, let view else { return }
            delivered = true
            Task { [weak self, weak view] in
                guard let self, let view else { return }
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard self.view === view else { return }
                self.onVerified(ZhihuishuCaptchaResult(validation: value, cookies: cookies.filter(ZhihuishuClient.isZhihuishuCookie)))
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true else { return action.request.url?.scheme == "https" ? .allow : .cancel }
            return action.request.url == ZhihuishuClient.loginURL && action.navigationType == .other ? .allow : .cancel
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { onFailure() }
    }
}
#if os(macOS)
extension CaptchaWebContainer: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeView(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.view = nil; dispose(view) }
}
#else
extension CaptchaWebContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeView(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.view = nil; dispose(view) }
}
#endif

enum ZhihuishuCaptchaPage {
    static func html(nonce: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:0;background:transparent}#captcha{width:100%;min-height:320px}</style>
        <script src="https://base2.zhihuishu.com/ableCaptcha/assets/yidun-captcha.js"></script>
        <script src="https://base2.zhihuishu.com/ableCaptcha/assets/ableCaptchaPCv2Common.js"></script>
        </head><body><div id="captcha"></div><script>
        (()=>{
          let sent=false;
          const post=(kind,validation='')=>window.webkit.messageHandlers.wustZhihuishuCaptcha.postMessage({nonce:'\(nonce)',kind,validation});
          try {
            new AbleCaptcha({source:1,capType:'common',eleCapId:'#captcha',width:'300px',
              popupTitle:'智慧树安全验证',enableClose:0,errorFallbackCount:3,defaultFallback:true,
              onSuccessAble:(a,r,result)=>{
                const value=result?.data?.validate;
                if(!sent && typeof value==='string' && value.length){sent=true;post('verified',value);}
              },
              onErrorAble:()=>post('error'), onLoadAble:instance=>instance.popUp(),
              onCloseAble:()=>{}, onFallbackAble:()=>{}
            });
          } catch(_) {post('error');}
        })();
        </script></body></html>
        """
    }
}
#endif
