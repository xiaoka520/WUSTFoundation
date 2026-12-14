#if canImport(SwiftUI) && canImport(WebKit)
import Testing
import WebKit
@testable import WUSTFoundation

@MainActor
struct WeLearnApplePresentationTests {
    @Test func hidesOnlyTheUnavailableOption() async throws {
        let view = WKWebView(frame: .zero)
        for host in ["appleid.apple.com", "idmsa.apple.com", "account.apple.com", "sso.sflep.com"] {
            view.loadHTMLString("""
                <input id="account"><button id="continue">继续</button>
                <button id="swp">通过通行密钥登录</button><small>需要 iOS 17、macOS Sonoma 或更高版本。</small>
                """, baseURL: URL(string: "https://\(host)/"))
            for _ in 0..<200 {
                if !view.isLoading && view.url?.host == host { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let origin = try await view.evaluateJavaScript("location.origin")
            try #require(origin as? String == "https://\(host)")
            _ = try await view.evaluateJavaScript(WeLearnAppleLoginView.passkeyPresentation,
                                                  in: nil, contentWorld: .defaultClient)
            _ = try await view.evaluateJavaScript("""
                document.body.insertAdjacentHTML('beforeend',
                  '<button id="later">Sign in with a passkey</button><small>Requires iOS 17, macOS Sonoma or later.</small>')
                """)
            let result = try await view.evaluateJavaScript("""
                Array.from(document.querySelectorAll('input,button,small'), el => getComputedStyle(el).display !== 'none')
                """)
            let show = host == "sso.sflep.com"
            #expect(result as? [Bool] == [true, true, show, show, show, show])
        }
    }
}
#endif
