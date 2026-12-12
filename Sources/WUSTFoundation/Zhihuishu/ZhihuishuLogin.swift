#if canImport(WebKit)
import Foundation
import WebKit

/// One isolated, nonpersistent Zhihuishu session per presentation and student.
@MainActor
public final class ZhihuishuLogin: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    public enum State: Equatable {
        case preparing, awaitingUser, signedIn, failed, cancelled
    }

    public private(set) var state: State = .preparing {
        didSet { if oldValue != state { onStateChange?(state) } }
    }
    public var onStateChange: ((State) -> Void)?
    public let webView: WKWebView
    private static let entry = URL(string: "https://login.zhihuishu.com/?origin=zhs")!
    private var credentials: (student: String, password: String)?
    private var preparation: Task<Void, Never>?
    private var verification: Task<Void, Never>?
    private var store: WKHTTPCookieStore { webView.configuration.websiteDataStore.httpCookieStore }

    /// The caller explicitly supplies the teaching password. WF does not save it.
    public init(client: WUSTLoginClient, teachingPassword: String) throws {
        guard !teachingPassword.isEmpty else { throw WUSTLoginClientError.invalidConfiguration }
        credentials = (client.username, teachingPassword)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        store.add(self)
        webView.load(URLRequest(url: Self.entry))
    }

    public func cancel() {
        guard state != .cancelled else { return }
        credentials = nil
        preparation?.cancel()
        verification?.cancel()
        store.remove(self)
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        webView.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                          modifiedSince: .distantPast) {}
        state = .cancelled
        onStateChange = nil
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if state == .awaitingUser { checkLogin(); return }
        guard state == .preparing, credentials != nil, preparation == nil else { return }
        guard webView.url == Self.entry else { fail(); return }
        preparation = Task { [weak self] in
            do {
                for _ in 0..<80 {
                    try Task.checkCancellation()
                    guard let self, self.state == .preparing else { return }
                    if try await self.prepareForm() { return }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                self?.fail()
            } catch {
                if !Task.isCancelled { self?.fail() }
            }
        }
    }

    private func fail() {
        guard state == .preparing else { return }
        credentials = nil
        state = .failed
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail()
    }

    private func prepareForm() async throws -> Bool {
        guard webView.url == Self.entry else { fail(); return true }
        let ready = try await webView.callAsyncJavaScript(Self.selectSchool, arguments: [:], in: nil, contentWorld: .defaultClient)
        guard ready as? Bool == true else { return false }
        try Task.checkCancellation()
        guard webView.url == Self.entry, let credentials else { fail(); return true }
        self.credentials = nil
        let filled = try await webView.callAsyncJavaScript(Self.fill,
            arguments: ["student": credentials.student, "password": credentials.password],
            in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard filled as? Bool == true else { fail(); return true }
        state = .awaitingUser
        return true
    }

    private static let form = """
    if (location.href !== 'https://login.zhihuishu.com/?origin=zhs' || window !== top) return false;
    const tab = document.getElementById('tab-2');
    const school = '武汉科技大学';
    const selected = () => tab?.getAttribute('aria-selected') === 'true'
      && document.querySelector('.login-form .school')?.innerText.trim() === school;
    const set = (input, value) => {
        input.value = value;
        input.dispatchEvent(new Event('input', {bubbles:true}));
    };
    """

    static let selectSchool = form + """
    if (!tab) return false;
    if (tab.getAttribute('aria-selected') !== 'true') { tab.click(); return false; }
    if (selected()) return true;
    const input = document.querySelector('.login-form .school input[name=school]');
    if (!input) return false;
    const item = [...document.querySelectorAll('.type-select-popper .el-select-dropdown__item')]
      .find(el => el.getClientRects().length && el.innerText.trim() === school);
    if (item) item.click();
    else if (input.value !== school) { input.click(); input.focus(); set(input, school); }
    return false;
    """

    static let fill = form + """
    if (!selected()) return false;
    const account = document.querySelector('.login-form input[name=username]');
    const secret = document.querySelector('.login-form input[type=password][name=password]');
    if (!account?.getClientRects().length || !secret?.getClientRects().length) return false;
    set(account, student);
    set(secret, password);
    return account.value === student && secret.value === password;
    """

    public func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        if state == .awaitingUser { checkLogin() }
    }

    /// A redirect or a successful slider alone is not proof of login.
    public func checkLogin() {
        guard state == .awaitingUser else { return }
        verification?.cancel()
        verification = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                guard let self, try await self.isLoggedIn(), !Task.isCancelled,
                      self.state == .awaitingUser else { return }
                self.store.remove(self)
                self.state = .signedIn
            } catch {
                // A failed status request leaves the form available for another check.
            }
        }
    }

    public func isLoggedIn() async throws -> Bool {
        guard state != .cancelled else { return false }
        let endpoint = URL(string: "https://user.zhihuishu.com/zhsuser/login/isLogin")!
        let configuration = URLSessionConfiguration.ephemeral
        guard let jar = configuration.httpCookieStorage else { return false }
        for cookie in await store.allCookies() {
            let domain = cookie.domain.lowercased()
            if ["zhihuishu.com", ".zhihuishu.com", "user.zhihuishu.com", ".user.zhihuishu.com"].contains(domain) {
                jar.setCookie(cookie)
            }
        }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: endpoint)
        guard state != .cancelled, response.url == endpoint, (response as? HTTPURLResponse)?.statusCode == 200 else {
            return false
        }
        struct Status: Decodable { let rt: Bool }
        let status = try JSONDecoder().decode(Status.self, from: data)
        return status.rt
    }
}
#endif
