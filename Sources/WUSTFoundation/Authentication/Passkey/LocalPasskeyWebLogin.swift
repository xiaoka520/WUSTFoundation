#if canImport(WebKit) && canImport(LocalAuthentication)
import Foundation
import CryptoKit
import LocalAuthentication
import WebKit

/// Experimental official-page host backed by `LocalPasskeyAuthenticator`.
/// The user signs in, performs the school's SMS check and clicks registration themselves.
/// Never reuse this configuration for arbitrary web content or inject it into Safari.
@MainActor
public final class LocalPasskeyWebLogin: NSObject, WKNavigationDelegate {
    /// 进入注册流程的地址。
    public static let registrationURL = URL(string: "https://auth.wust.edu.cn/personalInfo/personCenter/index.html#/accountsecurity")!
    /// 承载当前网页登录流程的视图。
    public let webView: WKWebView
    /// 接收当前流程诊断信息的可选回调。
    public var onDiagnostic: ((String) -> Void)?
    private let authenticator: LocalPasskeyAuthenticator
    private let handler: ReplyHandler
    private var registering = false
    private var operation: Task<Void, Never>?
    private var operationID: UUID?

    /// 使用系统默认的用户验证方式创建网页登录组件。
    public override convenience init() { self.init(verificationMode: .system) }

    /// 通过指定的本地用户验证方式完成网页通行密钥请求。
    public init(verificationMode: LocalPasskeyAuthenticator.VerificationMode) {
        self.authenticator = LocalPasskeyAuthenticator(verificationMode: verificationMode)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let handler = ReplyHandler()
        self.handler = handler
        configuration.userContentController.addScriptMessageHandler(handler, contentWorld: .page, name: "wfLocalPasskey")
        configuration.userContentController.addUserScript(WKUserScript(source: Self.script.replacingOccurrences(of: "__WF_AVAILABLE__", with: String(SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil))),
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.customUserAgent = AuthServerPasskeyService.userAgent
        handler.owner = self
        webView.navigationDelegate = self
    }

    /// Registration is enabled only after the host explicitly enters registration mode.
    /// Do not invoke this on background renewal or silently submit the school's final form.
    public func openRegistration() {
        registering = true
        webView.load(URLRequest(url: Self.registrationURL))
    }

    /// 终止当前网页登录流程，释放待处理的登录状态。
    public func cancel() {
        operation?.cancel()
        operation = nil
        operationID = nil
        webView.stopLoading()
    }

    /// Clears only this experiment's ephemeral cookies, preserving its binding identifiers.
    /// Call from an explicit foreground action to test a fresh assertion rather than SSO.
    public func openFreshLogin() async {
        cancel()
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in await store.allCookies() { await store.deleteCookie(cookie) }
        openLogin()
    }

    /// 打开通行密钥登录页面。完成或取消之前应保留登录对象。
    public func openLogin() {
        registering = false
        webView.load(URLRequest(url: UndergraduateWebLogin.url))
    }

    /// 检查登录过程中的页面导航，仅放行当前流程允许的目标。
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, url.scheme == "https", url.port == nil || url.port == 443,
              ["auth.wust.edu.cn", "bkjx.wust.edu.cn"].contains(url.host ?? "") else { return .cancel }
        if navigationAction.targetFrame?.isMainFrame == true {
            operation?.cancel()
            operation = nil
            operationID = nil
        }
        return .allow
    }

    private func reply(to message: WKScriptMessage) async throws -> [String: Any] {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == "auth.wust.edu.cn",
              message.frameInfo.securityOrigin.port == 0 || message.frameInfo.securityOrigin.port == 443,
              webView.url?.host == "auth.wust.edu.cn", webView.url?.scheme == "https",
              let body = message.body as? [String: Any], let operation = body["operation"] as? String,
              let options = body["options"] as? [String: Any] else {
            throw LocalPasskeyAuthenticator.Failure.invalidRequest
        }
        let data = try JSONSerialization.data(withJSONObject: options)
        if operation == "create" {
            guard registering, webView.url?.path.hasPrefix("/personalInfo/") == true else {
                throw LocalPasskeyAuthenticator.Failure.invalidRequest
            }
            let response = try await authenticator.create(optionsJSON: data)
            guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any] else {
                throw LocalPasskeyAuthenticator.Failure.invalidRequest
            }
            return object
        }
        guard operation == "get", webView.url?.path == "/authserver/login" else {
            throw LocalPasskeyAuthenticator.Failure.invalidRequest
        }
        // Reuse the same strict options parser as the HTTP protocol. The local requestId never
        // leaves this parser and is not substituted into the school's actual submission.
        let envelope: [String: Any] = ["result": ["request": ["requestId": "local-browser-request",
            "publicKeyCredentialRequestOptions": options]]]
        let request = try AuthServerPasskeyService.parseRequest(JSONSerialization.data(withJSONObject: envelope)).options
        onDiagnostic?(authenticator.verificationMode.requiresUserVerification
            ? "执行系统身份验证" : "静默实验：未执行系统验证，签名声明 UP=1、UV=1")
        let value = try await authenticator.assert(request)
        onDiagnostic?("本机签名成功，交由学校校验")
        try AuthServerPasskeyService.validate(value, for: request)
        return ["id": AuthServerPasskeyService.encode(value.credentialID), "type": "public-key",
            "response": ["authenticatorData": AuthServerPasskeyService.encode(value.authenticatorData),
                "clientDataJSON": AuthServerPasskeyService.encode(value.clientDataJSON),
                "signature": AuthServerPasskeyService.encode(value.signature),
                "userHandle": value.userHandle.map(AuthServerPasskeyService.encode) as Any? ?? NSNull()],
            "clientExtensionResults": [String: String]()]
    }

    private final class ReplyHandler: NSObject, WKScriptMessageHandlerWithReply {
        weak var owner: LocalPasskeyWebLogin?
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard let owner else { replyHandler(nil, "认证器已关闭"); return }
            if message.frameInfo.isMainFrame,
               message.frameInfo.securityOrigin.protocol == "https",
               message.frameInfo.securityOrigin.host == "auth.wust.edu.cn",
               message.frameInfo.securityOrigin.port == 0 || message.frameInfo.securityOrigin.port == 443,
               owner.webView.url?.host == "auth.wust.edu.cn",
               let body = message.body as? [String: Any], body["operation"] as? String == "diagnostic",
               let options = body["options"] as? [String: Any], let phase = options["phase"] as? String,
               ["ready", "setup-error", "create-forward", "get-forward", "page-error"].contains(phase) {
                owner.onDiagnostic?("网页桥接：" + phase)
                replyHandler([:], nil)
                return
            }
            guard owner.operation == nil else { replyHandler(nil, "请先完成当前通行密钥请求"); return }
            let id = UUID()
            owner.operationID = id
            owner.operation = Task { @MainActor in
                defer {
                    if owner.operationID == id { owner.operation = nil; owner.operationID = nil }
                }
                do {
                    let result = try await owner.reply(to: message)
                    try Task.checkCancellation()
                    replyHandler(result, nil)
                } catch {
                    let message: String
                    if let failure = error as? LocalPasskeyAuthenticator.Failure { message = failure.localizedDescription }
                    else { message = "桥接请求未完成（" + String(describing: type(of: error)) + "）" }
                    owner.onDiagnostic?(message)
                    replyHandler(nil, message)
                }
            }
        }
    }

    private static let script = #"""
    (() => {
      if (location.origin !== 'https://auth.wust.edu.cn' || window.top !== window) return;
      const diagnose = phase => window.webkit.messageHandlers.wfLocalPasskey.postMessage({operation: 'diagnostic', options: {phase}}).catch(() => {});
      const pageError = () => diagnose('page-error');
      window.addEventListener('unhandledrejection', pageError);
      window.addEventListener('error', pageError);
      try {
      const encode = value => {
        const bytes = new Uint8Array(value);
        if (bytes.byteLength > 65536) throw new Error('Oversized credential data');
        let text = ''; for (const byte of bytes) text += String.fromCharCode(byte);
        return btoa(text).replace(/\+/g, '-').replace(/\//g, '_').replace(/=/g, '');
      };
      const decode = text => {
        const value = text.replace(/-/g, '+').replace(/_/g, '/');
        const bytes = atob(value + '='.repeat((4 - value.length % 4) % 4));
        return Uint8Array.from(bytes, c => c.charCodeAt(0)).buffer;
      };
      const forward = async (operation, options) => {
        diagnose(operation + '-forward');
        if (!options || !options.publicKey) throw new Error('Missing WebAuthn options');
        try {
        const source = options.publicKey;
        const publicKey = {...source, challenge: encode(source.challenge)};
        if (operation === 'create') {
          publicKey.user = {...source.user, id: encode(source.user.id)};
          publicKey.excludeCredentials = (source.excludeCredentials || []).map(c => ({...c, id: encode(c.id)}));
        } else {
          publicKey.allowCredentials = (source.allowCredentials || []).map(c => ({...c, id: encode(c.id)}));
        }
        const result = await window.webkit.messageHandlers.wfLocalPasskey.postMessage({operation, options: publicKey});
        const response = {};
        for (const [key, value] of Object.entries(result.response)) response[key] = value === null ? null : decode(value);
        return {type: 'public-key', id: result.id, rawId: decode(result.id), response,
                getClientExtensionResults: () => ({})};
        } catch (error) { pageError(error); throw error; }
      };
      // This view is an explicit custom authenticator host, not an attempt to access Apple
      // Passwords. It does not touch Safari or replace credentials in any other web view.
      // WebKit can expose different container wrappers on subsequent property reads.
      // Install on their shared prototype so the site's later lookup uses our bridge.
      const credentials = navigator.credentials;
      const prototype = Object.getPrototypeOf(credentials);
      Object.defineProperty(prototype, 'create', {configurable: true, writable: true,
        value: o => forward('create', o)});
      Object.defineProperty(prototype, 'get', {configurable: true, writable: true,
        value: o => forward('get', o)});
      if (navigator.credentials.create !== prototype.create || navigator.credentials.get !== prototype.get)
        throw new Error('Credential bridge installation failed');
      if (window.PublicKeyCredential) {
        Object.defineProperty(PublicKeyCredential, 'isUserVerifyingPlatformAuthenticatorAvailable',
                              {value: async () => __WF_AVAILABLE__});
      }
      diagnose('ready');
      } catch (_) { diagnose('setup-error'); }
    })();
    """#
}
#endif
