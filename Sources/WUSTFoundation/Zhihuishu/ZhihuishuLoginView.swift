#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI

/// Native credentials/consent UI with the official CAPTCHA shown only when submitting.
/// The host must retain the returned client to keep the independent Zhihuishu session alive.
@MainActor
public struct ZhihuishuLoginView: View {
    @State private var studentID: String
    @State private var password: String
    @State private var acceptedTerms = false
    @State private var showingCaptcha = false
    @State private var submitting = false
    @State private var message = ""
    @State private var client: ZhihuishuClient?
    @State private var task: Task<Void, Never>?
    @State private var completed = false
    private let onSignedIn: @MainActor (ZhihuishuClient) -> Void
    private let onCancel: @MainActor () -> Void

    public init(studentID: String = "", password: String = "",
                onSignedIn: @escaping @MainActor (ZhihuishuClient) -> Void,
                onCancel: @escaping @MainActor () -> Void = {}) {
        _studentID = State(initialValue: studentID); _password = State(initialValue: password)
        self.onSignedIn = onSignedIn; self.onCancel = onCancel
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("智慧树登录").font(.title2.bold())
            Text("武汉科技大学 · 学号登录").foregroundStyle(.secondary)
            TextField("学号（非手机号）", text: $studentID).textFieldStyle(.roundedBorder).disabled(submitting)
            SecureField("智慧树学号登录密码", text: $password).textFieldStyle(.roundedBorder).disabled(submitting)
            Text("智慧树是第三方服务。请确认后再向智慧树提交账号密码。").font(.caption).foregroundStyle(.secondary)
            Toggle("我已阅读并同意以下协议和隐私政策", isOn: $acceptedTerms).disabled(submitting)
            HStack {
                Link("用户协议", destination: URL(string: "https://login.zhihuishu.com/protocal")!)
                Link("隐私政策", destination: URL(string: "https://login.zhihuishu.com/privacyPolicy")!)
                Link("AI 服务协议", destination: URL(string: "https://zhs-app-h5.zhihuishu.com/#/aiAgreementv2")!)
            }.font(.caption)
            if !message.isEmpty { Text(message).font(.callout).accessibilityLabel(message) }
            Link("在智慧树官网处理账号问题", destination: URL(string: "https://login.zhihuishu.com/?origin=zhs")!).font(.caption)
            HStack {
                Button("取消") { cancel(); onCancel() }
                Spacer()
                if submitting { ProgressView().controlSize(.small) }
                Button("登录") { begin() }
                    .disabled(submitting || showingCaptcha || !acceptedTerms || studentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(minWidth: 300, idealWidth: 420, maxWidth: 480)
        .sheet(isPresented: $showingCaptcha) {
            ZhihuishuCaptchaView(onVerified: { result in
                showingCaptcha = false
                submit(result)
            }, onCancel: { showingCaptcha = false; client = nil; message = "已取消验证，可以重新登录。" })
        }
        .onDisappear { if !completed { cancel() } }
    }
    private func begin() {
        do {
            client = try ZhihuishuClient(studentID: studentID)
            #if os(macOS) || os(iOS)
            submit(nil)
            #else
            message = "请完成智慧树的安全验证。"
            showingCaptcha = true
            #endif
        } catch { message = "请输入有效学号。" }
    }
    private func submit(_ result: ZhihuishuCaptchaResult?) {
        guard let client else { return }
        submitting = true
        message = "正在登录智慧树…"
        task = Task {
            defer { submitting = false; task = nil }
            do {
                if let result {
                    try await client.login(password: password, verification: result, hasAcceptedTerms: acceptedTerms)
                } else {
                    #if os(macOS) || os(iOS)
                    try await client.loginAutomatically(password: password, hasAcceptedTerms: acceptedTerms)
                    #else
                    throw ZhihuishuLoginError.additionalVerificationRequired
                    #endif
                }
                try Task.checkCancellation()
                password = ""
                completed = true
                message = "登录成功"
                onSignedIn(client)
            } catch is CancellationError { message = "登录已取消。" }
            catch let error as ZhihuishuLoginError { message = error.localizedDescription }
            catch {
                #if os(macOS) || os(iOS)
                if error is ZhihuishuAutomaticCaptchaError || error is SliderCaptchaError {
                    message = "自动安全验证未完成，请重试。"
                } else { message = "登录未完成，请重试。" }
                #else
                message = "登录未完成，请重试。"
                #endif
            }
        }
    }
    private func cancel() {
        task?.cancel(); task = nil; password = ""
        if let client { Task { await client.logout() } }
        client = nil
    }
}
#endif
