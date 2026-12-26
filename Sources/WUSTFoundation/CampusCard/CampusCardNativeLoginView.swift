#if canImport(SwiftUI)
import SwiftUI
import ImageIO

@MainActor
public struct CampusCardNativeLoginView: View {
    @State private var account: String
    @State private var password = ""
    @State private var captcha = ""
    @State private var challenge: CampusCardLogin?
    @State private var image: Image?
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    private let onSignedIn: @MainActor (CampusCardClient) -> Void

    public init(account: String = "", onSignedIn: @escaping @MainActor (CampusCardClient) -> Void) {
        _account = State(initialValue: account)
        self.onSignedIn = onSignedIn
    }

    public var body: some View {
        Form {
            Section("一卡通登录") {
                TextField("学工号", text: $account).disableAutocorrection(true)
                SecureField("校园卡密码", text: $password)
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
                .disabled(challenge == nil || password.isEmpty || account.isEmpty || captcha.isEmpty)
                if let message { Text(message).foregroundStyle(.red).font(.callout) }
            } footer: {
                Text("登录即同意一校通用户协议和隐私声明")
            }
        }
        .disabled(operation != nil)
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

    private func run(submit: Bool) {
        guard operation == nil else { return }
        message = nil
        operation = Task {
            defer { if !Task.isCancelled { operation = nil } }
            if submit, let challenge {
                do {
                    let client = try await challenge.login(account: account, password: password, captcha: captcha)
                    try Task.checkCancellation()
                    password = ""
                    onSignedIn(client)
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
                    throw CampusCardError.invalidResponse
                }
                image = Image(decorative: cgImage, scale: 1)
                challenge = next
            } catch {
                guard !Task.isCancelled else { return }
                message = message ?? error.localizedDescription
            }
        }
    }
}
#endif
