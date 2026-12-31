#if canImport(SwiftUI)
import SwiftUI
import ImageIO

@MainActor
public struct CampusCardNativeLoginView: View {
    /// The host can style the form while this view owns the challenge and login lifecycle.
    public struct Fields {
        @Binding public var account: String
        @Binding public var password: String
        @Binding public var captcha: String
        public let image: Image?
        public let message: String?
        public let busy: Bool
        public let canSubmit: Bool
        public let reload: @MainActor () -> Void
        public let submit: @MainActor () -> Void
    }

    private var content: ((Fields) -> AnyView)?
    @State private var account: String
    @State private var password = ""
    @State private var captcha = ""
    @State private var challenge: CampusCardLogin?
    @State private var image: Image?
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    private let onAuthenticated: @MainActor (CampusCardClient, String, String) -> Void

    public init(account: String = "", onSignedIn: @escaping @MainActor (CampusCardClient) -> Void) {
        _account = State(initialValue: account)
        self.onAuthenticated = { client, _, _ in onSignedIn(client) }
    }

    public init<Content: View>(
        account: String = "", onSignedIn: @escaping @MainActor (CampusCardClient) -> Void,
        @ViewBuilder content: @escaping (Fields) -> Content
    ) {
        self.init(account: account, onSignedIn: onSignedIn)
        self.content = { AnyView(content($0)) }
    }

    /// For hosts offering local credential storage. Only passes the exact submitted
    /// account and password after a successful login, never during challenge refresh.
    public init<Content: View>(
        account: String = "",
        onAuthenticated: @escaping @MainActor (_ client: CampusCardClient, _ account: String, _ password: String) -> Void,
        @ViewBuilder content: @escaping (Fields) -> Content
    ) {
        _account = State(initialValue: account)
        self.onAuthenticated = onAuthenticated
        self.content = { AnyView(content($0)) }
    }

    private var canSubmit: Bool {
        challenge != nil && CampusCardLogin.isValidPassword(password) && !account.isEmpty && !captcha.isEmpty && operation == nil
    }

    public var body: some View {
        Group {
            if let content {
                content(Fields(account: $account, password: $password, captcha: $captcha,
                               image: image, message: message, busy: operation != nil, canSubmit: canSubmit,
                               reload: { run(submit: false) }, submit: { run(submit: true) }))
            } else {
                defaultForm
            }
        }
        .onAppear { if challenge == nil { run(submit: false) } }
        .onDisappear {
            operation?.cancel()
            operation = nil
            password = ""
            captcha = ""
            challenge = nil
            image = nil
        }
    }

    private var defaultForm: some View {
        Form {
            Section("一卡通登录") {
                TextField("学工号", text: $account).disableAutocorrection(true)
                SecureField("6 位数字校园卡密码", text: $password)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .onChange(of: password) { value in
                        let digits = CampusCardLogin.passwordInput(value)
                        if value != digits { password = digits }
                    }
                HStack {
                    TextField("图形验证码", text: $captcha).disableAutocorrection(true)
                    Button {
                        run(submit: false)
                    } label: {
                        if let image {
                            image.resizable().scaledToFit().frame(width: 108, height: 44)
                        } else {
                            Text("获取验证码")
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("更换验证码")
                }
            }
            Section {
                Button { run(submit: true) } label: {
                    HStack {
                        Spacer()
                        if operation != nil { ProgressView().controlSize(.small) }
                        Text("登录")
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
                if let message { Text(message).foregroundStyle(.red).font(.callout) }
            } footer: {
                Text("登录即同意一卡通用户协议和隐私声明")
            }
        }
        .disabled(operation != nil)
    }

    private func run(submit: Bool) {
        guard operation == nil, !submit || canSubmit else { return }
        message = nil
        operation = Task {
            defer { if !Task.isCancelled { operation = nil } }
            if submit, let challenge {
                do {
                    let submittedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
                    let submittedPassword = password
                    let client = try await challenge.login(account: submittedAccount, password: submittedPassword, captcha: captcha)
                    try Task.checkCancellation()
                    password = ""
                    onAuthenticated(client, submittedAccount, submittedPassword)
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    message = error.localizedDescription
                }
            }
            captcha = ""
            challenge = nil
            image = nil
            do {
                let next = try await CampusCardLogin.challenge()
                try Task.checkCancellation()
                guard let source = CGImageSourceCreateWithData(next.imageData as CFData, nil),
                      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    throw WUSTOperation.cardLogin.issue(.business(.invalidImage), "captcha")
                }
                image = Image(decorative: cgImage, scale: 1)
                challenge = next
                do {
                    let code = try await next.recognizedCaptcha()
                    try Task.checkCancellation()
                    captcha = code
                } catch {
                    guard !Task.isCancelled else { return }
                    // Keep the same challenge and image for manual correction or refresh.
                }
            } catch {
                guard !Task.isCancelled else { return }
                message = message ?? error.localizedDescription
            }
        }
    }
}
#endif
