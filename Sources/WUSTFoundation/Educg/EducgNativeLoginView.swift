#if canImport(SwiftUI)
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Independent Educg credentials. The caller owns presentation and secure session storage.
@MainActor
public struct EducgNativeLoginView: View {
    @State private var account: String
    @State private var restoring: Bool
    @State private var retry = 0
    @State private var restoreError: String?
    private let snapshot: EducgSessionSnapshot?
    @State private var password = ""
    @State private var code = ""
    @State private var challenge: EducgLogin?
    @State private var image: Image?
    @State private var message = ""
    @State private var operation: Task<Void, Never>?
    private let onSignedIn: @MainActor (EducgClient) -> Void

    public init(onSignedIn: @escaping @MainActor (EducgClient) -> Void) {
        self.init(snapshot: nil, onSignedIn: onSignedIn)
    }

    public init(snapshot: EducgSessionSnapshot?, onSignedIn: @escaping @MainActor (EducgClient) -> Void) {
        self.snapshot = snapshot
        _account = State(initialValue: snapshot?.account ?? "")
        _restoring = State(initialValue: snapshot != nil)
        self.onSignedIn = onSignedIn
    }

    public var body: some View {
        if restoring, let snapshot {
            VStack(spacing: 16) {
                if let restoreError {
                    Text(restoreError)
                    Button("重试") {
                        self.restoreError = nil
                        retry += 1
                    }
                    Button("使用账号登录") { restoring = false }
                } else {
                    ProgressView("正在恢复希冀会话")
                }
            }
            .task(id: retry) {
                do {
                    let client = try await EducgClient.restoreSession(snapshot)
                    try Task.checkCancellation()
                    if let client { onSignedIn(client) }
                    else { restoring = false }
                } catch {
                    guard !Task.isCancelled else { return }
                    restoreError = error.localizedDescription
                }
            }
        } else {
            loginForm
        }
    }

    private var loginForm: some View {
        Form {
            Section("希冀独立账号") {
                TextField("希冀账号（学号）", text: $account)
                    .disableAutocorrection(true)
                    .onChange(of: account) { _ in resetChallenge() }
                SecureField("希冀密码", text: $password)
            }
            Section("登录验证") {
                HStack {
                    if let image {
                        image.resizable().scaledToFit().frame(width: 130, height: 48)
                            .accessibilityLabel("希冀验证码图片")
                    }
                    Button(image == nil ? "获取登录表单" : "换一张") { run(submit: false) }
                        .disabled(account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if image != nil {
                    TextField("输入图片中的字符", text: $code)
                        .disableAutocorrection(true)
                        #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
            if operation != nil { ProgressView() }
            Button("登录希冀") { run(submit: true) }
                .disabled(challenge == nil || password.isEmpty || (challenge?.requiresCaptcha == true && code.trimmingCharacters(in: .whitespaces).isEmpty))
        }
        .disabled(operation != nil)
        .onDisappear {
            operation?.cancel()
            operation = nil
            password = ""
            resetChallenge()
        }
    }

    private func resetChallenge() {
        challenge = nil
        image = nil
        code = ""
        message = ""
    }

    private func run(submit: Bool) {
        guard operation == nil else { return }
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { operation = nil } }
            do {
                if submit, let challenge {
                    let client = try await challenge.login(password: password, captchaCode: code)
                    try Task.checkCancellation()
                    password = ""
                    resetChallenge()
                    onSignedIn(client)
                } else {
                    resetChallenge()
                    let next = try await EducgLogin.prepare(account: account)
                    try Task.checkCancellation()
                    challenge = next
                    guard next.requiresCaptcha else { return }
                    #if os(macOS)
                    guard let bitmap = NSImage(data: next.captchaImage) else { throw EducgError.invalidPage }
                    image = Image(nsImage: bitmap)
                    #else
                    guard let bitmap = UIImage(data: next.captchaImage) else { throw EducgError.invalidPage }
                    image = Image(uiImage: bitmap)
                    #endif
                    do {
                        let bytes = next.captchaImage
                        let recognition = try await Task.detached(priority: .userInitiated) {
                            try EducgCaptchaRecognizer().recognize(imageData: bytes)
                        }.value
                        try Task.checkCancellation()
                        code = recognition.code
                        message = "已自动填入识别结果，请核对后登录。"
                    } catch {
                        try Task.checkCancellation()
                        // Keep this challenge and its original image for manual entry.
                        message = "未能可靠识别，请输入图片中的字符，或换一张。"
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                resetChallenge()
                message = error.localizedDescription
            }
        }
    }
}
#endif
