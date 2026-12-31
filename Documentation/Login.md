# 登录与会话接入

## 创建 client

```swift
let client = try WUSTLoginClient(username: loginAccount)
```

每个账号复用一个客户端。优先恢复已有会话，业务站点失败时先恢复该站点。网络错误或单个站点失效时不要重复提交密码。

## 密码登录与二次验证

先按 [接入指南](Manual.md) 调用 `login(password:)`。返回 `.codeRequired` 时，从 `challenge.methods` 选择验证方式。短信或企业微信验证码由用户确认后请求，手动 OTP 跳过发送步骤。

```swift
let sending = try await client.requestCode(method, for: challenge)
```

遵守返回的重发等待时间。用户输入验证码后，在同一客户端上继续。

```swift
let result = try await client.submitCode(code, method: method, for: challenge)
```

`.schoolAuthenticated` 表示学校身份已确认，教务会话仍不可用。此时保留学校登录状态。用户放弃验证时调用 `await client.cancelReAuthLogin()`。

## 在输入密码期间预热

```swift
// 放在 SwiftUI 的 .task 或由页面持有的异步 Task 中，保持界面可输入。
try await client.prepareAuthServerLogin()
```

```swift
let outcome = try await client.login(password: password)
```

```swift
// 放弃登录时取消预热
await client.cancelAuthServerLoginPreparation()
```

## 独立手动滑块组件

```swift
import SwiftUI
import WUSTFoundation

@MainActor
struct ManualLoginButton: View {
    let client: WUSTLoginClient
    @Binding var password: String
    @State private var verification: ManualSliderCaptchaSession?
    @State private var working = false
    @State private var continuing = false
    @State private var message = ""

    var body: some View {
        VStack {
            Button("手动滑块登录") {
                guard !working else { return }
                working = true
                Task {
                    do { verification = try await client.prepareManualAuthServerLogin() }
                    catch { message = "无法开始验证"; working = false }
                }
            }.disabled(working || password.isEmpty)
            Text(message)
        }
        .sheet(item: $verification, onDismiss: {
            // 组件会在成功前离开界面时取消其会话；这里恢复 App 的按钮状态。
            if !continuing {
                working = false
            }
        }) { session in
            ManualSliderCaptchaView(session: session, onVerified: {
                continuing = true
                verification = nil
                Task {
                    defer { continuing = false; working = false }
                    do {
                        let result = try await client.loginWithManualAuthServer(
                            password: password, verification: session
                        )
                        if case .authenticated = result { message = "登录完成" }
                    } catch let error as AuthServerCredentialError {
                        message = error.localizedDescription
                    } catch { message = "登录未完成，请重试或使用官方网页登录" }
                }
            }, onCancel: { verification = nil })
        }
    }
}
```

## 新版手机号短信登录

```swift
let resendAfterSeconds = try await client.sendLoginSMSCode(to: phoneOrStudentID)
let result = try await client.loginWithSMSCode(smsCode)
```

## 官方网页登录

```swift
let webView = UndergraduateWebLogin.makeWebView()
webView.load(URLRequest(url: UndergraduateWebLogin.entryURL))
// 用户进入教务页面后，由 App 的按钮或页面状态处理调用：
let result = try await UndergraduateWebLogin.complete(in: webView, using: client)
```

## 登录结果和业务查询

```swift
switch try await client.ensureSession() {
case .authenticated:
    let student = try await client.fetchStudentInfo()
    let terms = try await client.fetchAcademicTerms()
case .schoolAuthenticated:
    break // 保留 client，展示教务暂不可用，其他业务按各自会话继续
case .loginRequired:
    break // App 展示登录界面
}
```

## 会话恢复

教务会话就绪以教务业务校验为准。宿主可将 `withSchoolSession` 获取的账号 Cookie 与 `schoolLoginUserAgent` 一起加密保存在本机。重启后优先通过 `adoptUndergraduateWebSession` 复核教务会话，必要时再通过 `exchangeSchoolCookiesForTeachingSession` 换票。两者均可传回原 `loginUserAgent`。旧快照没有该字段时沿用默认请求头。

`restoreServiceCookies(_:for:)` 仅接收指定站点的安全 Cookie，不会把客户端标记成已登录。业务请求成功后，可用 `serviceCookies(for:)` 更新本站快照，并通过 `SchoolSiteSessions.confirm(_:using:)` 允许未来独立发生的过期再次恢复。`prepareSchoolService(_:refreshing:)` 合并同站并发换票，已确认业务会话失效时传入 `refreshing: true`。该接口返回 `false` 不能单独作为重新登录的依据。

业务站点拒绝会话时，宿主可在同一账号的新客户端上用 `restoreSchoolSSOSession(_:loginUserAgent:)` 单独核验统一认证。只有缺少可用凭据或统一认证自身明确返回登录表单时才返回 `false`。成功时还须核对个人中心学号。网络错误、未知页面、网关验证、身份不匹配及个人中心自身拒绝均抛错，宿主不得据此重新登录。宿主负责合并同一账号的恢复任务，退出时取消未完成的任务并丢弃旧结果。

## 退出和并发

```swift
try await client.logout()
```

## 默认 IPv4 与 IPv6 开关

```swift
let client = try WUSTLoginClient(username: account)

// 允许 IPv6：交回系统选择 IPv4/IPv6，不强制使用 IPv6。
let dualStackClient = try WUSTLoginClient(username: account, allowsIPv6: true)
```

## 通行密钥（学校“生物识别登录”）

```swift
let binding = AuthServerPasskeyBinding(
    userID: existingSchoolBinding.userID,
    deviceID: existingSchoolBinding.deviceID
)
let result = try await client.loginWithPasskey(binding: binding) { request in
    // 宿主在系统/受支持的认证器中完成用户验证，返回本次挑战的真实签名。
    // 必须使用 request.challenge、relyingPartyID 和 allowedCredentialIDs，要求用户验证。
    try await authenticator.assert(request)
}
```

## 原生自动登记设备密钥

```swift
// 在 MainActor 上创建。默认 .system，不会自动启用静默实验。
let authenticator = LocalPasskeyAuthenticator()
let registration = try await client.makePasskeyRegistration(deviceName: "FiveEggs")
let outcome = try await registration.register(using: authenticator)
switch outcome {
case .registered(let result):
    // 学校已确认成功；由 App 按当前账号加密保存 result.binding。
    // result.credentialID 标识宿主钥匙串中的本机密钥。
    saveBinding(result.binding)
case .verificationRequired(let challenge):
    // 原生展示 challenge.methods / maskedPhone / maskedEmail。
    showVerification(challenge)
}
```

```swift
let receipt = try await registration.sendVerificationCode(method: .phone, challengeID: challenge.id)
// 展示 receipt.resendAfterSeconds，等待用户输入；不会自动发送短信或邮箱验证码。
try await registration.submitVerification(method: .phone, code: userCode, challengeID: challenge.id)
// 同一个对象继续；验证成功后自动获取新注册挑战、创建密钥并完成登记。
let resumed = try await registration.register(using: authenticator)
```

## 找回密码

```swift
let recovery = AuthServerPasswordRecovery()
let accountCaptcha = try await recovery.loadCaptcha()
// 用 accountCaptcha.image 显示验证码，等待用户填写。
let methods = try await recovery.identifyAccount(account, captcha: accountCaptcha, answer: accountAnswer)
```

- **手机短信** `loadCaptcha()` 获取第二张图片，用户填完后调用 `sendSMS(to:countryCode:captcha:answer:)`。区号默认 `+86`，号码本身无需加区号。收到短信后调用 `verifyCode(_:via: .sms)`。
- **邮箱** `sendEmail(to:)` 向绑定邮箱发送验证邮件。用户可以在浏览器打开邮件中的学校链接，也可以将链接交给 App，由 App 在新的 `AuthServerPasswordRecovery` 上调用 `verifyEmailLink(_:)`。该方法校验链接并返回学校确认的账号，因此 App 重启后也可以从邮件链接继续。
- **企业微信** `sendEnterpriseWeChatCode()` 发送验证码，用户填写后调用 `verifyCode(_:via: .enterpriseWeChat)`。

三个发送方法均返回再次发送前应等待的秒数。学校拒绝发送时，`AuthServerPasswordRecoveryError.rejected` 会在服务端提供该信息时附上剩余等待时间。

短信、企业微信或邮件链接验证通过后，可用 `passwordRequirements()` 读取学校当前要求。用户输入并确认新密码后，调用 `resetPassword(to:confirmation:)`。重置成功后请重新登录。

如果返回的方式为空，由宿主 App 提示用户前往学校官方找回页 `AuthServerPasswordRecovery.website`。

## 可选信任当前设备

```swift
let result = try await client.submitReAuthCode(code, trustDevice: userChoseTrust)
// 使用已保存的 OTP
let otpResult = try await client.submitReAuthOTPCode(trustDevice: userChoseTrust)
```

## 注意事项

退出或切换账号时取消旧请求并清理对应凭据。通行密钥示例中的认证器与绑定由宿主提供，使用学校域名凭据需具备相应授权。找回密码和信任设备都需要用户明确确认。
