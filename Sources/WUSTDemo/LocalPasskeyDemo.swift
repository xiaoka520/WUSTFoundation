#if os(macOS)
import AppKit
import WUSTFoundation

/// Foreground host for manual school registration and fresh-session login checks.
@MainActor
final class LocalPasskeyDemo: NSObject, NSWindowDelegate {
    private static var verificationMode: LocalPasskeyAuthenticator.VerificationMode {
        CommandLine.arguments.contains("--local-passkey-silent") ? .silentExperiment : .system
    }
    private let login = LocalPasskeyWebLogin(verificationMode: LocalPasskeyDemo.verificationMode)
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 800),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let status = NSTextField(wrappingLabelWithString: "等待学校页面")
    private var continuation: CheckedContinuation<Void, Never>?
    private static var active: LocalPasskeyDemo?

    static func run() async {
        let demo = LocalPasskeyDemo()
        active = demo
        await demo.present()
        active = nil
    }

    private func present() async {
        NSApplication.shared.setActivationPolicy(.regular)
        let menu = NSMenu()
        let item = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出密钥实验", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        menu.addItem(item)
        NSApplication.shared.mainMenu = menu
        window.title = "五颗蛋 · 本机通行密钥实验"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let register = NSButton(title: "学校注册页面", target: self, action: #selector(openRegistration))
        let signIn = NSButton(title: "清除实验会话并测试登录", target: self, action: #selector(openLogin))
        let notice = NSTextField(wrappingLabelWithString: Self.verificationMode == .silentExperiment
            ? "静默实验：不执行系统身份验证，登录签名声明 UP=1、UV=1，不代表真实用户验证。请在学校页面注册设备，再测试登录。"
            : "请在学校页面完成身份验证并注册设备。创建和使用密钥时需要系统验证；私钥保留在本机 Secure Enclave。")
        login.onDiagnostic = { [weak self] text in
            guard let self else { return }
            let previous = self.status.stringValue
            self.status.stringValue = previous == "等待学校页面" ? text
                : String((previous + " → " + text).suffix(600))
        }
        let actions = NSStackView(views: [register, signIn])
        let tools = NSStackView(views: [actions, notice, status])
        tools.orientation = .vertical
        tools.alignment = .leading
        tools.spacing = 6
        status.textColor = .secondaryLabelColor
        tools.translatesAutoresizingMaskIntoConstraints = false
        let web = login.webView
        web.isInspectable = true
        web.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(tools)
        content.addSubview(web)
        window.contentView = content
        NSLayoutConstraint.activate([
            tools.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tools.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tools.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            web.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 10),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            login.openRegistration()
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
        }
    }
    @objc private func openRegistration() { login.openRegistration() }
    @objc private func openLogin() { Task { await login.openFreshLogin() } }
    func windowWillClose(_ notification: Notification) {
        login.cancel()
        continuation?.resume()
        continuation = nil
    }
}
#endif
