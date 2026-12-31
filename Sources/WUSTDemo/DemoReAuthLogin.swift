#if os(macOS)
import AppKit
#endif
import Foundation
import WUSTFoundation

/// Terminal interaction for secondary verification (reAuth) on the same client.
/// Priority: stored OTP > SMS > Enterprise WeChat. Every code is sent only after the user
/// explicitly confirms. Seeds, URIs and codes are never printed.
enum DemoReAuthLogin {
    static func enterCode(_ challenge: WUSTCodeChallenge, client: WUSTLoginClient) async throws -> WUSTLoginResult {
        for (index, method) in challenge.methods.enumerated() {
            log("\(index + 1)  \(method.displayName)")
        }
        if challenge.methods.contains(.otp) { log("b  绑定或导入令牌") }
        log("请选择验证方式，直接回车取消。")
        let choice = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if choice == "b", challenge.methods.contains(.otp) { return try await bindOrImportOTP(client: client) }
        guard let index = Int(choice), index > 0, index <= challenge.methods.count else {
            await client.cancelReAuthLogin()
            throw CancellationError()
        }
        let method = challenge.methods[index - 1]
        if method != .otp {
            log("输入 y 发送验证码，其他输入取消。")
            guard readLine()?.lowercased() == "y" else {
                await client.cancelReAuthLogin()
                throw CancellationError()
            }
            if case .cooldown = try await client.requestCode(method, for: challenge) {
                log("发送受限，可输入已收到的验证码。")
            }
        }
        while true {
            let code = try await DemoPasswordInput.readCode(label: method.displayName)
            do { return try await client.submitCode(code, method: method, for: challenge) }
            catch let failure as WUSTFailure where failure.recovery == .enterCode {
                log("验证码错误，输入 y 重新输入。")
                guard readLine()?.lowercased() == "y" else {
                    await client.cancelReAuthLogin()
                    throw CancellationError()
                }
            }
        }
    }

    /// Runs the password login and, if the server demands secondary verification, completes
    /// it on the same client. Any other error propagates unchanged.
    static func run(label: String, client: WUSTLoginClient,
                     login: () async throws -> WUSTLoginResult) async throws -> WUSTLoginResult {
        do {
            return try await login()
        } catch let failure as WUSTFailure where failure.code == .codeRequired {
            guard let challenge = await client.pendingReAuthChallenge else { throw failure }
            return try await complete(client: client, challenge: challenge)
        } catch let failure as WUSTFailure where failure.code == .wrongCode || failure.code == .otpLimit {
            // The library already tried the stored OTP automatically and it did not pass. The
            // challenge is still pending: offer fallbacks, never retry the same OTP silently.
            guard await client.pendingReAuthChallenge != nil else { throw failure }
            log("自动 OTP 未通过（\(message(for: failure))）。")
            return try await fallbackAfterOTPFailure(client: client)
        }
    }

    private static func fallbackAfterOTPFailure(client: WUSTLoginClient) async throws -> WUSTLoginResult {
        let challenge = await client.pendingReAuthChallenge
        log("输入 s 改用短信，w 改用企业微信，b 重新绑定/导入 OTP，其他输入取消：")
        switch readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "s" where challenge?.availableMethods.contains(.sms) == true:
            return try await codeMethod(.sms, client: client)
        case "w" where challenge?.availableMethods.contains(.weCom) == true:
            return try await codeMethod(.weCom, client: client)
        case "b" where challenge?.availableMethods.contains(.otp) == true:
            return try await bindOrImportOTP(client: client)
        default:
            await client.cancelReAuthLogin()
            log("已取消二次验证。")
            throw CancellationError()
        }
    }

    private static func complete(client: WUSTLoginClient, challenge: AuthServerReAuthChallenge) async throws -> WUSTLoginResult {
        log("学校要求完成二次验证（\(reason(challenge))）。学校开放的方式：\(challenge.availableMethods.map(\.displayName).joined(separator: "、"))。")
        if let hint = challenge.accountHint { log("账号：\(hint)") }
        let offersOTP = challenge.availableMethods.contains(.otp)
        let stored = await client.otpStatus()

        // 1. Stored OTP + school offers OTP: default automatic path (priority OTP > SMS > WeCom).
        if offersOTP, case .configured(let issuer, let accountLabel) = stored {
            log("本机已保存确认过的 OTP 令牌\(issuer.map { "（\($0)）" } ?? "")\(accountLabel.map { " \($0)" } ?? "")，将自动用它完成验证。")
            do {
                _ = try await client.selectOTPMethod()
            } catch {
                log("无法切换到 OTP 方式（\(message(for: error))）。")
                return try await codeMethod(.sms, client: client)
            }
            do {
                let result = try await client.submitReAuthOTPCode()
                if case .authenticated = result { log("OTP 二次验证通过，原登录已恢复。") }
                return result
            } catch {
                log("OTP 未通过（\(message(for: error))）。")
                log("输入 r 重新输入 OTP 验证器的六位码，b 绑定/重新导入 OTP，s 改用短信，w 改用企业微信，其他输入取消：")
                switch readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "r":
                    return try await otpEntryLoop(client: client)
                case "b":
                    return try await bindOrImportOTP(client: client)
                case "s":
                    return try await codeMethod(.sms, client: client)
                case "w":
                    return try await codeMethod(.weCom, client: client)
                default:
                    await client.cancelReAuthLogin()
                    log("已取消二次验证。")
                    throw CancellationError()
                }
            }
        }

        // 2. Choose a method (priority order: OTP, SMS, WeCom), with explicit confirmation.
        let supported = challenge.availableMethods.filter(\.isSupported).sorted { lhs, rhs in priority(lhs) < priority(rhs) }
        guard !supported.isEmpty else {
            await client.cancelReAuthLogin()
            log("学校未向该账号开放 OTP、短信或企业微信验证方式，请在官方网页登录中完成。")
            throw AuthServerReAuthError.methodUnavailable(.sms)
        }
        log("可用方式：")
        if supported.contains(.otp) {
            if case .configured = stored { log("  o  OTP 安全令牌（本机已保存）") }
            else { log("  o  OTP 安全令牌（本机未配置；可选择绑定新令牌或导入已有令牌链接）") }
        }
        if supported.contains(.sms) { log("  s  短信验证码") }
        if supported.contains(.weCom) { log("  w  企业微信验证码") }
        log("请选择方式，其他输入取消：")
        let choice = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch choice {
        case "o" where supported.contains(.otp):
            if case .configured = stored { return try await otpMethod(client: client) }
            return try await bindOrImportOTP(client: client)
        case "s" where supported.contains(.sms):
            return try await codeMethod(.sms, client: client)
        case "w" where supported.contains(.weCom):
            return try await codeMethod(.weCom, client: client)
        default:
            await client.cancelReAuthLogin()
            log("已取消二次验证。")
            throw CancellationError()
        }
    }

    private static func priority(_ method: AuthServerReAuthMethod) -> Int {
        switch method { case .otp: 0; case .sms: 1; case .weCom: 2; default: 3 }
    }

    private static func reason(_ challenge: AuthServerReAuthChallenge) -> String {
        switch challenge.reason {
        case .multifactor: "校外IP/多因子校验"
        case .sleepAccount: "认证会话需要再次确认"
        case .ipAnomaly: "异地登录"
        case .unknown: "二次认证"
        }
    }

    private static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription { return text }
        if let urlError = error as? URLError { return "网络错误（URLError \(urlError.code.rawValue)）" }
        return String(reflecting: type(of: error))
    }

    // MARK: - OTP

    /// Selects OTP at the school and verifies with the stored secret (bounded attempts).
    private static func otpMethod(client: WUSTLoginClient) async throws -> WUSTLoginResult {
        do {
            _ = try await client.selectOTPMethod()
        } catch {
            log("无法切换到 OTP 方式（\(message(for: error))）。")
            throw error
        }
        return try await otpEntryLoop(client: client)
    }

    /// Verifies with the stored secret. The library generates the code itself; the user's
    /// six-digit input is only used to confirm a freshly imported token (see confirmImportedSecret).
    private static func otpEntryLoop(client: WUSTLoginClient) async throws -> WUSTLoginResult {
        while true {
            do {
                let result = try await client.submitReAuthOTPCode()
                if case .authenticated = result { log("OTP 二次验证通过，原登录已恢复。") }
                return result
            } catch {
                log("OTP 未通过（\(message(for: error))）。")
                log("输入 r 重试，f 改用短信，其他输入取消：")
                switch readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "r": continue
                case "f": return try await codeMethod(.sms, client: client)
                default:
                    await client.cancelReAuthLogin()
                    log("已取消二次验证。")
                    throw CancellationError()
                }
            }
        }
    }

    /// No local secret: bind a new token (school issues a QR after phone/e-mail verification)
    /// or import an existing otpauth link / QR image. The secret is kept in memory until the
    /// user's own six-digit code matches locally and the school accepts it; only then Keychain.
    private static func bindOrImportOTP(client: WUSTLoginClient) async throws -> WUSTLoginResult {
        guard try await client.selectOTPMethod() != nil else {
            await client.cancelReAuthLogin()
            throw WUSTLoginClientError.verificationNotPending
        }
        log("输入 b 绑定新令牌（学校发短信/邮箱验证后显示二维码），i 导入已有令牌（粘贴 otpauth 链接或二维码图片路径），其他输入取消：")
        var hasStored = false
        if case .configured = await client.otpStatus() { hasStored = true }
        if hasStored { log("q 用本机已保存的令牌验证（库自动生成动态码，无需输入）") }
        switch readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "b":
            let qrImageData = try await bindNewOTP(client: client)
            return try await confirmImported(imageData: qrImageData, client: client)
        case "i":
            log("输入 l 粘贴令牌链接（不回显到日志），p 从本机二维码图片读取，其他输入取消：")
            switch readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "l":
                let link = try await DemoPasswordInput.readSecretLine(prompt: "粘贴令牌链接（不回显）", multiline: true)
                _ = try await client.importOTP(.uri(link))
                return try await confirmImportedSecret(client: client)
            case "p":
                let path = try await DemoPasswordInput.readSecretLine(prompt: "二维码图片路径：")
                guard let data = FileManager.default.contents(atPath: path) else {
                    await client.cancelReAuthLogin()
                    log("图片不可读，已取消二次验证。")
                    throw CancellationError()
                }
                _ = try await client.importOTP(.qrImage(data))
                return try await confirmImportedSecret(client: client)
            default:
                await client.cancelReAuthLogin()
                log("已取消二次验证。")
                throw CancellationError()
            }
        case "q" where hasStored:
            return try await otpEntryLoop(client: client)
        default:
            await client.cancelReAuthLogin()
            log("已取消二次验证。")
            throw CancellationError()
        }
    }

    /// Phone/e-mail verification (default phone) -> school QR image. Nothing is sent without "y".
    private static func bindNewOTP(client: WUSTLoginClient) async throws -> Data {
        guard let options = await client.otpBindingOptions() else {
            await client.cancelReAuthLogin()
            throw AuthServerReAuthService.OTPBindingError.noVerificationChannel
        }
        guard options.phoneAvailable || options.emailAvailable else {
            await client.cancelReAuthLogin()
            log("账号没有可用于 OTP 绑定验证的手机号或邮箱。")
            throw AuthServerReAuthService.OTPBindingError.noVerificationChannel
        }
        var channel: AuthServerReAuthService.OTPVerificationChannel = .phone
        if options.phoneAvailable && options.emailAvailable {
            log("验证方式：短信\(options.maskedPhone.map { "（\($0)）" } ?? "") 或 邮箱\(options.maskedEmail.map { "（\($0)）" } ?? "")。输入 s 短信（默认），e 邮箱：")
            if readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "e" { channel = .email }
        } else {
            channel = options.phoneAvailable ? .phone : .email
            log("验证方式：\(channel == .phone ? "短信\(options.maskedPhone.map { "（\($0)）" } ?? "")" : "邮箱\(options.maskedEmail.map { "（\($0)）" } ?? "")")")
        }
        log("输入 y 发送绑定验证码，其他输入取消：")
        guard readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "y" else {
            await client.cancelReAuthLogin()
            log("已取消二次验证。")
            throw CancellationError()
        }
        let receipt = try await client.sendOTPBindingCode(channel: channel)
        if let seconds = receipt.resendAfterSeconds { log("服务器要求 \(seconds) 秒后才可再次发送。") }
        let code = try await DemoPasswordInput.readCode(label: channel == .phone ? "绑定验证短信码" : "绑定验证邮箱码")
        let image = try await client.fetchOTPBindingQRCode(code: code, channel: channel)
        log("学校已签发 OTP 绑定二维码（图像不会打印到控制台）。即将在窗口中显示，请用验证器 / 数盾OTP 小程序扫码。")
        #if os(macOS)
        do {
            try await OTPQRWindow.show(imageData: image)
        } catch {
            await client.cancelReAuthLogin()
            log("已取消二次验证，令牌未保存。")
            throw CancellationError()
        }
        #endif
        return image
    }

    private static func confirmImported(imageData: Data, client: WUSTLoginClient) async throws -> WUSTLoginResult {
        _ = try await client.importOTP(.qrImage(imageData))
        return try await confirmImportedSecret(client: client)
    }

    /// The user must save the token in their authenticator first, then enter its current code.
    private static func confirmImportedSecret(client: WUSTLoginClient) async throws -> WUSTLoginResult {
        log("令牌已解析并在内存中暂存（不会打印）。请先用验证器/数盾OTP 小程序保存该令牌，再输入验证器当前显示的六位动态码；本地核对一致且学校接受后才会保存到钥匙串。")
        while true {
            let code = try await DemoPasswordInput.readCode(label: "验证器当前六位动态码")
            do {
                let result = try await client.confirmOTPImport(code: code)
                if case .authenticated = result { log("OTP 已通过本地核对和学校验证，令牌已保存到本机钥匙串；原登录已恢复。") }
                return result
            } catch let failure as WUSTFailure where failure.code == .wrongCode {
                log("输入的六位码与导入的令牌不一致。请确认验证器已保存同一条目、手机时间准确。输入 y 重试，其他输入取消：")
                if readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "y" {
                    await client.cancelReAuthLogin()
                    log("已取消二次验证，令牌未保存。")
                    throw CancellationError()
                }
            } catch {
                log("学校未接受（\(message(for: error))），令牌未保存。输入 f 改用短信，其他输入取消：")
                if readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "f" {
                    return try await codeMethod(.sms, client: client)
                }
                await client.cancelReAuthLogin()
                log("已取消二次验证，令牌未保存。")
                throw CancellationError()
            }
        }
    }

    // MARK: - SMS / WeCom

    private static func codeMethod(_ method: AuthServerReAuthMethod, client: WUSTLoginClient) async throws -> WUSTLoginResult {
        while true {
            switch try await requestCode(method, client: client) {
            case .sent: log("服务器已确认发送\(method.displayName)。")
            case .cooldown(let seconds): log("发送过于频繁\(seconds.map { "，请约 \($0) 秒后再试" } ?? "")。若已收到验证码可直接输入。")
            }
            while true {
                let code = try await DemoPasswordInput.readCode(label: method == .sms ? "学校短信验证码" : "企业微信验证码")
                do {
                    let result = try await client.submitReAuthCode(code)
                    if case .authenticated = result { log("二次验证通过，原登录已恢复。") }
                    return result
                } catch let failure as WUSTFailure where failure.code == .wrongCode {
                    log("验证码错误。输入 y 重新输入，r 重新发送，其他输入取消：")
                    switch readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "y": continue
                    case "r": break
                    default:
                        await client.cancelReAuthLogin()
                        log("已取消二次验证。")
                        throw CancellationError()
                    }
                    break
                }
            }
        }
    }

    private static func requestCode(_ method: AuthServerReAuthMethod, client: WUSTLoginClient) async throws -> AuthServerReAuthSMSSending {
        log("输入 y 发送\(method.displayName)到账号绑定渠道（接收方由学校服务器决定），其他输入取消：")
        guard readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "y" else {
            await client.cancelReAuthLogin()
            log("已取消二次验证。")
            throw CancellationError()
        }
        let sending = method == .sms ? try await client.sendReAuthSMSCode() : try await client.sendReAuthWeComCode()
        if case .sent(let receipt) = sending {
            if let seconds = receipt.resendAfterSeconds { log("服务器要求 \(seconds) 秒后才可再次发送。") }
            if let mobile = receipt.maskedMobile { log("接收号码：\(mobile)") }
        }
        return sending
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}

#if os(macOS)
/// Small window that shows the binding QR image so the token app can scan it. The image is held
/// in memory for the binding flow.
@MainActor
final class OTPQRWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private var throwingContinuation: CheckedContinuation<Void, Error>?

    private static var activeViewer: OTPQRWindow?

    /// Returns normally only after "我已保存，继续". Closing the window throws CancellationError.
    static func show(imageData: Data) async throws {
        let viewer = OTPQRWindow()
        Self.activeViewer = viewer   // strong reference for the whole await (delegate/target retention)
        defer { Self.activeViewer = nil }
        try await withCheckedThrowingContinuation { continuation in
            viewer.throwingContinuation = continuation
            viewer.present(imageData: imageData)
        }
    }

    private func present(imageData: Data) {
        guard let image = NSImage(data: imageData), let reps = image.representations.first else {
            Self.logStatic("二维码图像无法显示，请用官方页面扫码。")
            throwingContinuation?.resume(throwing: CancellationError()); throwingContinuation = nil
            return
        }
        let scale: CGFloat = reps.pixelsWide > 400 ? 1 : 2
        let width = CGFloat(reps.pixelsWide) * scale, height = CGFloat(reps.pixelsHigh) * scale
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: max(width, 360), height: height + 120),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "OTP 绑定二维码 · 请用验证器扫码"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let imageView = NSImageView(frame: NSRect(x: (window.frame.width - width) / 2, y: 100, width: width, height: height))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.image = image
        let hint = NSTextField(labelWithString: "扫码后请在验证器中确认已保存该令牌，然后点「我已保存，继续」。")
        hint.frame.origin = NSPoint(x: 20, y: 70)
        hint.frame.size.width = window.frame.width - 40
        let done = NSButton(title: "我已保存，继续", target: self, action: #selector(doneClicked))
        done.keyEquivalent = "\r"
        done.frame.origin = NSPoint(x: window.frame.width - 140, y: 30)
        window.contentView?.addSubview(imageView)
        window.contentView?.addSubview(hint)
        window.contentView?.addSubview(done)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    /// Only the explicit button counts as "saved, continue".
    @objc private func doneClicked() {
        imageViewClear()
        let pending = throwingContinuation
        throwingContinuation = nil
        window.close()
        pending?.resume()
    }

    /// Closing the window (red button / Esc / app quit) is a cancellation, not a confirmation.
    func windowWillClose(_ notification: Notification) {
        imageViewClear()
        let pending = throwingContinuation
        throwingContinuation = nil
        pending?.resume(throwing: CancellationError())
    }

    private func imageViewClear() {
        for view in window.contentView?.subviews ?? [] { if let iv = view as? NSImageView { iv.image = nil } }
    }

    private static func logStatic(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
#endif
