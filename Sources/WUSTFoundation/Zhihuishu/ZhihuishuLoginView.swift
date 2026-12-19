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
    private let lockedStudentID: String?
    private let manualOnly: Bool
    private var account: String { lockedStudentID ?? studentID }
    private var busy: Bool { submitting || showingCaptcha || completed }
    private var canSubmit: Bool {
        !busy && acceptedTerms && !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }
    private let onSignedIn: @MainActor (ZhihuishuClient) -> Void
    private let onCancel: @MainActor () -> Void

    public init(studentID: String = "", password: String = "",
                lockStudentID: Bool = false, manualOnly: Bool = false,
                onSignedIn: @escaping @MainActor (ZhihuishuClient) -> Void,
                onCancel: @escaping @MainActor () -> Void = {}) {
        lockedStudentID = lockStudentID ? studentID : nil
        self.manualOnly = manualOnly
        _studentID = State(initialValue: studentID); _password = State(initialValue: password)
        self.onSignedIn = onSignedIn; self.onCancel = onCancel
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("智慧树登录").font(.title2.bold())
            Text("武汉科技大学 · 学号登录").foregroundStyle(.secondary)
            if let lockedStudentID {
                Text("学号  \(lockedStudentID)")
            } else {
                TextField("学号（非手机号）", text: $studentID).textFieldStyle(.roundedBorder).disabled(busy)
            }
            SecureField("智慧树学号登录密码", text: $password).textFieldStyle(.roundedBorder).disabled(busy)
            Text("智慧树是第三方服务。请确认后再向智慧树提交账号密码。").font(.caption).foregroundStyle(.secondary)
            Toggle("我已阅读并同意以下协议和隐私政策", isOn: $acceptedTerms).disabled(busy)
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
                #if os(macOS) || os(iOS)
                if !manualOnly {
                    Button("手动验证") { begin(manual: true) }.disabled(!canSubmit)
                }
                #endif
                Button(manualOnly ? "手动验证并登录" : "登录") { begin(manual: manualOnly) }
                    .disabled(!canSubmit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(minWidth: 300, idealWidth: 420, maxWidth: 480)
        .sheet(isPresented: $showingCaptcha, onDismiss: {
            if !submitting && !completed && !showingCaptcha { client = nil }
        }) {
            ZhihuishuCaptchaView(onVerified: { result in
                guard showingCaptcha, !submitting, !completed else { return }
                showingCaptcha = false
                submit(result)
            }, onCancel: { showingCaptcha = false; client = nil; message = "已取消验证，可以重新登录。" })
        }
        .onDisappear { if !completed { cancel() } }
    }
    private func begin(manual: Bool) {
        guard canSubmit else { return }
        do {
            client = try ZhihuishuClient(studentID: account)
            #if os(macOS) || os(iOS)
            if !manual { submit(nil); return }
            #endif
            message = "请完成智慧树的安全验证。"
            showingCaptcha = true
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
            catch ZhihuishuLoginError.schoolChanged {
                guard !Task.isCancelled else { return }
                message = ZhihuishuLoginError.schoolChanged.localizedDescription
                showingCaptcha = true
            }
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
        showingCaptcha = false
        task?.cancel(); task = nil; password = ""
        if let client { Task { await client.logout() } }
        client = nil
    }
}
#endif
