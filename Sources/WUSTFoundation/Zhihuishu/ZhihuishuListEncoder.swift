#if canImport(WebKit)
import Foundation
import WebKit

/// Only the official parameter encoder runs here. This store receives no user
/// cookies, headers or task responses. Its network access is limited to the
/// two dependencies and the provider's parameter service.
@MainActor
final class ZHSListEncoder {
    private let view: WKWebView
    private var ready = false
    private var unavailable = Set<Int>()
    private static let html = """
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src https://base1.zhihuishu.com https://base2.zhihuishu.com; connect-src https://appcomm-user.zhihuishu.com; base-uri 'none'; form-action 'none'">
    <script src="https://base1.zhihuishu.com/able-commons/resources/uploader/client/js/jquery/jquery-1.7.2.min.js"></script>
    <script src="https://base2.zhihuishu.com/js/2.js"></script>
    """

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = ZhihuishuClient.userAgent
        view.loadHTMLString(Self.html, baseURL: ZHSCoursePage.directory)
    }

    func close() { view.stopLoading() }

    func encode(_ parameters: [String: Int], service: Int) async throws -> String {
        guard !unavailable.contains(service) else { throw ZhihuishuListFailure.unavailable }
        if !ready {
            for _ in 0..<80 {
                try Task.checkCancellation()
                if (try? await view.evaluateJavaScript("typeof labc === 'function' && typeof yxyz === 'function' && typeof $ === 'function'")) as? Bool == true {
                    ready = true
                    break
                }
                try await Task.sleep(nanoseconds: 75_000_000)
            }
            guard ready else {
                unavailable = [3, 13]
                throw ZhihuishuListFailure.timedOut
            }
        }
        try Task.checkCancellation()
        // Keep the service context in the isolated page and reuse it across pages.
        unavailable.insert(service)
        let result = try await view.callAsyncJavaScript("""
            const contexts = window.wfContexts ??= Object.create(null);
            const context = contexts[service] ??= labc(service);
            return await Promise.race([
              Promise.resolve(context).then(value => yxyz(params, value)),
              new Promise(resolve => setTimeout(() => resolve(null), 6000))
            ]);
            """, arguments: ["params": parameters, "service": service], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        guard let value = result as? String, !value.isEmpty, value.utf8.count <= 8192,
              Data(base64Encoded: value) != nil else { throw ZhihuishuListFailure.invalid }
        unavailable.remove(service)
        return value
    }
}
#endif
