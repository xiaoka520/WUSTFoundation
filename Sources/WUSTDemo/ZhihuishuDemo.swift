#if os(macOS)
import AppKit
import WebKit
import WUSTFoundation

@MainActor
final class ZhihuishuDemo: NSObject, NSWindowDelegate {
    private let login: ZhihuishuLogin
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private var completion: CheckedContinuation<Void, Error>?

    init(client: WUSTLoginClient, password: String) throws {
        login = try ZhihuishuLogin(client: client, teachingPassword: password)
    }

    static func preview() async throws {
        let client = try WUSTLoginClient(username: "WF-preview", allowsIPv6: true)
        let login = try ZhihuishuLogin(client: client, teachingPassword: "preview-only")
        defer { login.cancel() }
        login.webView.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        for _ in 0..<120 {
            try await Task.sleep(nanoseconds: 250_000_000)
            if login.state != .preparing { break }
        }
        guard login.state == .awaitingUser, try await !login.isLoggedIn() else {
            throw WUSTLoginClientError.notAuthenticated
        }
        print("已验证武汉科技大学学号登录表单，使用占位值，未提交。")
    }

    func run() async throws {
        NSApplication.shared.setActivationPolicy(.regular)
        window.title = "智慧树 · 武汉科技大学 · 请确认协议并在网页完成登录验证"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = login.webView
        defer { login.cancel() }
        try await withCheckedThrowingContinuation { pending in
            completion = pending
            login.onStateChange = { [weak self] state in
                switch state {
                case .signedIn: self?.finish(.success(()))
                case .failed: self?.finish(.failure(WUSTLoginClientError.notAuthenticated))
                default: break
                }
            }
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
        }
        print("智慧树已确认登录。")
    }

    private func finish(_ result: Result<Void, Error>) {
        let pending = completion
        completion = nil
        window.close()
        pending?.resume(with: result)
    }

    func windowWillClose(_ notification: Notification) {
        completion?.resume(throwing: CancellationError())
        completion = nil
    }
}
#endif
