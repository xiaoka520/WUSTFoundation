# 登录与会话接入

更新：2026-12-03。新增校外网络短信/企业微信二次验证。学校登录入口统一使用 `/authserver/login`。旧 `/lyuapServer` 登录、RSA 密码编码、TGT 存取与换票、旧短信二次验证及 aTrust 自动认证链路已移除。算术验证码的 `VisionCaptchaSolver` 保留为独立图片识别工具，不参与新版登录。

## 创建 client

```swift
let client = try WUSTLoginClient(username: loginAccount)
```

每个账号保留一个 client。`username` 是提交密码登录时使用的账号，可填写官网支持的学号或手机号。登录身份由学校认证结果确定。初始化只建立独立的临时 URLSession，不发送请求。App 可以通过 `sessionConfiguration:` 提供超时或 URLProtocol 配置；包使用隔离的内存 Cookie 容器，不继承其他 client 的登录。

已删除旧初始化参数 `deviceID`、`credential`、`credentialStore`、`maxCaptchaAttempts` 和 `captchaSolver`。`UnionCredentialStore`、`currentCredential()`、旧 `login(password:)`、`sendSMSCode()`、`submitSMSCode(_:password:)` 也已删除，调用方需要迁移到以下新版入口。

## 新版密码登录

```swift
let result = try await client.loginWithAuthServer(
    password: password,
    maxSliderAttempts: 3
)
```

该入口读取实际表单的动态令牌与密码加密参数，在同一临时会话完成滑块验证并提交密码。`maxSliderAttempts` 允许 1～5，统计实际服务端校验次数；定位不可靠的图片立即换图，不消耗校验次数，每轮另有十张的连续弃图上限。

滑块通过不代表登录完成。包会确认学校认证，并尝试建立教务会话。教务暂时不可用、但个人中心独立确认学校认证成功时，返回 `schoolAuthenticated`；教务也可用时返回 `authenticated(cookie:)`。仅 `loginRequired` 表示仍需登录；失败不会覆盖之前的有效会话。

密码由调用方提供，库不保存密码，不自动重试账号密码登录。App 自行决定密码输入与安全存储策略。

### 在输入密码期间预热

登录组件出现时，从界面任务调用：

```swift
// 放在 SwiftUI 的 .task 或由页面持有的异步 Task 中，保持界面可输入。
try await client.prepareAuthServerLogin()
```

这个方法先读取动态登录表单、获取并定位验证码、按刷新帧及丢帧生成一份轨迹，然后返回。它不需要密码，不提交滑块验证，也不提交登录表单。用户输入密码的同时，轨迹的 1400 毫秒准备时间继续累计。点数随 60/120Hz 节拍及丢帧量变化，不固定为 61 点。

用户点击登录后仍调用原接口：

```swift
let result = try await client.loginWithAuthServer(password: password)
```

提交会消费同一个 client 内保存的临时会话、表单、验证码和轨迹。若轨迹已准备满 1400 毫秒，直接发起滑块校验；未满时只等待剩余时间。确认滑块业务码为成功后，才提交密码，最后检查教务会话并读取学生信息。没有调用预热时，原入口仍能完整执行登录。

库对预热结果采用 **30 秒的本地缓存上限**，从开始读取表单计时；这不是学校公布的验证码有效期。超过上限时，提交前会重新读取表单、取图并生成轨迹。服务端提前拒绝验证码时，按 `maxSliderAttempts` 换图重试，新的挑战有独立等待时间；不会因为预热而增加重试额度，也不会自动重复提交密码。失败的预热会被清除，App 可显示错误并让用户重试。

同一 client 的并发预热会共享同一任务；取消其中的预热任务会取消这份共享准备。切换账号应使用对应账号的 client。页面退出或切换登录方式时，取消页面任务并丢弃尚未使用的结果：

```swift
await client.cancelAuthServerLoginPreparation()
```

此取消方法不取消已经开始的登录；退出整个 client 使用 `logout()`。退出、接入另一份已验证会话、开始短信登录，也会清理尚未消费的密码预热。结果消费一次后即移除，不能跨次或跨会话复用。App 若记录诊断，预热与提交传入同一回调即可将取图、轨迹生成和实际提交串在同一份日志中。

## 独立手动滑块组件

`ManualSliderCaptchaView` 是 SwiftUI 包装的 WKWebView 组件，显示学校网页原生滑块验证区域和取消、重新加载按钮。可用于 iOS 15+、macOS 15+、visionOS 1+ 的下游 App；由 App 自行选择 sheet、popover 或窗口，建议宽 340～400 点，最小宽 300 点。

通过同一个 `WUSTLoginClient` 创建 `ManualSliderCaptchaSession`。组件使用包内生成的独立 HTML 宿主，直接从学校的 `toSliderCaptcha.htl` 加载原始滑块片段及其样式、JavaScript，仅补充 jQuery 和官方加密脚本依赖。WKWebView 不加载完整登录页或 `login.js`，也没有账号输入框、密码输入框和登录表单。拖动、图片加载、失败刷新及校验请求均由官方组件处理；已移除自绘的 SwiftUI 拖动条和原生手势采样。密码不会传入 WKWebView，网页也不允许自动提交登录表单。

WKWebView 使用独立的临时网站数据存储，从本次登录会话同步 Cookie。私有桥接仅接受指定 HTTPS 验证组件主文档、当前页面标识的消息，并确认实际校验响应业务码为 `1` 后才接回状态。回传时同步验证后的 Cookie；原生 URLSession 预先获取的登录表单和 execution 始终保留在库内，组件不会再次请求登录页来替换它们。只有完成状态同步后才调用 `onVerified`。这仍需要联网访问学校验证码服务，不是离线验证组件。

以下示例由 App 持有账号 client 和密码输入，不把密码传入验证码界面：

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

`onVerified` 只表示滑块校验成功，尚未提交密码。必须使用同一个 client、同一个 session 调用 `loginWithManualAuthServer`；不要在回调里调用自动登录入口。续接接口消费会话一次，使用原表单和原 Cookie 容器提交密码，然后沿用现有的教务 Cookie 与学生信息页面检查，成功才替换 client 会话。密码提交失败后需重新开始，不重复提交旧挑战或旧登录表单。

取消按钮或组件在成功前离开界面会立即关闭临时会话。下游也可主动调用 `session.cancel()` 或 `await client.cancelManualAuthServerLogin()`。退出 client、替换手动会话、开始自动密码或短信登录会作废旧手动会话；其他 client 创建的 session 不能用来续接。对共享的同一个 client，不要同时启动不同登录方式。

官方滑块内的刷新、失败处理由学校脚本负责；外层“重新加载”重新建立网页验证上下文，旧页面不能再接回结果。库采用本地 120 秒的页面交互上限，以及验证成功后的 120 秒续接上限，这些是客户端限制，不是学校公布的有效期；服务端可能更早拒绝。验证阶段失败、过期或取消不会提交密码。加载失败会提示重新加载或使用官方完整登录页。

该入口当前只接入密码登录，短信仍使用现有短信/官方网页入口。手势及可访问性支持由学校网页组件决定，下游应保留官方完整登录页。组件不把密码、图片、Cookie 或手动轨迹写入日志文件，不向外暴露校验协议的密钥，也不改写学校脚本生成的轨迹。

macOS Demo 支持登录菜单 `6` 或 `swift run WUSTDemo --manual-slider-login`。它读取密码后只弹出官方滑块区域，验证成功再续接登录；`--prompt-password` 可强制重新输入。`swift run WUSTDemo --manual-slider-preview` 只打开匿名官方滑块预览，不读取本地账号密码文件，也不提交密码。

macOS Demo 的入口运行 AppKit 事件循环，异步登录任务在循环内执行，使窗口和 WKWebView 能正常接收鼠标、触摸与关闭事件；下游 SwiftUI/AppKit App 使用自身已有的事件循环即可。

测试覆盖合成协议响应、网页脚本桥接与会话轮换；另已通过匿名 GET 核对当前官网组件入口，但尚未据此宣称真人拖动通过或真实账号登录验收通过。

### 单独处理账号或密码错误

服务器明确返回账号或密码拒绝文本时，密码登录接口抛出独立的 `AuthServerCredentialError.invalidCredentials`，不再使用通用的 `AuthServerLoginError.loginNotCompleted`。App 可单独捕获它并提示“账号或密码错误，请检查后重试”。学校若没有区分账号与密码，库也不推断一定是密码错。

密码或通行密钥登录返回统一认证登录表单时，若可见错误区明确提示“账号已冻结”或“账号已锁定”，优先抛出 `AuthServerCredentialError.accountFrozen`。调用方应停止自动重试和切换登录方式。该错误不推断解冻时间。更新依赖时请补齐对该枚举的穷举匹配。

只有可信登录响应中指定错误区域的明确凭据拒绝文本才会触发 `.invalidCredentials`。验证码错误、账号锁定、密码过期、额外认证、未知页面和网络错误不会被归类为密码错误；未知的登录失败仍保留 `loginNotCompleted`。库不自动重新提交密码，Demo 也单独打印凭据错误提示。错误消息不附带账号、密码或原始响应内容。

## 校外网络的短信 / 企业微信二次验证

密码正确后，若学校服务器实际导航到 `https://auth.wust.edu.cn/authserver/reAuthCheck/reAuthLoginView.do?isMultifactor=true&service=…`（页面文案"你本次为校外IP登录…需完成多因子校验"），密码登录接口抛出 **`AuthServerLoginError.reAuthRequired(challenge)`**。这是与密码错误（`AuthServerCredentialError`）和泛化的 `loginNotCompleted` 不同的可恢复状态；库不做本地网络探测，只认服务器响应。挑战只在其产生的同一 client 内有效，不保存密码。

```swift
do {
    let result = try await client.loginWithAuthServer(password: password)
} catch AuthServerLoginError.reAuthRequired(let challenge) {
    // challenge.availableMethods / currentMethod / accountHint 用于展示。
    // 由用户明确选择并确认后发送（短信或企业微信验证码），库不会自动发送：
    let sending = try await client.sendReAuthSMSCode()      // 或 client.sendReAuthWeComCode()
    // sending: .sent(receipt) / .cooldown(seconds)
    let result = try await client.submitReAuthCode(code)     // 错码抛 AuthServerReAuthError.rejected(.invalidCode)，可重试
}
```

短信为 `reAuthType=3`（`authCodeTypeName=reAuthDynamicCodeType`），企业微信验证码为 `reAuthType=4`（`reAuthWChatDynamicCodeType`），均通过 `/authserver/dynamicCode/getDynamicCodeByReauth.do` 发送、`/authserver/reAuthCheck/reAuthSubmit.do` 提交，接收账号为页面的 `reAuthUserId`。若页面当前方式不是所选方式，库先调用 `/authserver/reAuthCheck/changeReAuthType.do` 切换，并更新 `client.pendingReAuthChallenge`。这只是**二次验证**，不是企业微信扫码登录；OTP、人脸、安全令牌等方式暂不支持，挑战中会列出并由 App 引导官方网页登录。

提交被服务器接受后，库按官方脚本继续 `GET /authserver/login?service=原service` 完成票据签发，再沿用教务会话与学生信息页面校验，通过后才返回 `.authenticated`；服务器 JSON 本身不算成功。`reAuth_unauthorized`/过期会丢弃挑战需重新登录；未知业务码只有在真实落到目标 service 时才视为通过。

| API | 说明 |
|---|---|
| `client.pendingReAuthChallenge` | 当前待验证挑战，nil 表示没有 |
| `client.sendReAuthSMSCode()` / `sendReAuthWeComCode()` | 发送一次验证码；`.cooldown` 表示冷却中，已收到的码仍可提交 |
| `client.submitReAuthCode(_:)` | 提交；错码保持待验证可重试，成功恢复原登录 |
| `await client.cancelReAuthLogin()` | 放弃验证并丢弃会话；之后的提交抛 `verificationNotPending` |

开始新的密码/短信/手动滑块登录、`logout()`、`cancelReAuthLogin()` 都会清理待验证状态；`AuthServerReAuthError` 实现 `LocalizedError`。Demo 菜单 4 / 6 在出现挑战时提示选择短信或企业微信，输入 `y` 才发送。

## 安全令牌 OTP 二次验证

优先级 **OTP > 短信 > 企业微信**。`loginWithAuthServer` / `loginWithManualAuthServer` 遇到二次验证且本机已有确认过的 OTP 令牌、学校开放 OTP 时，**库内自动选择 OTP 并验证**：成功直接返回 `.authenticated`；失败保留挑战与令牌并抛 `WUSTLoginClient.OTPVerificationError`（`.rejectedByServer` / `.attemptsExhausted`），App 再用同一 client 调 `sendReAuthSMSCode()`/`sendReAuthWeComCode()` 回退，期间不会自动发送任何消息。手动验证用 `submitReAuthOTPCode()`（`otpCode` 字段，不是 `dynamicCode`），通过后同样走 CAS 续接与教务会话校验。库不判断也不展示学校侧"已绑定/未绑定"状态（学校页面本身不区分，且该判断不可靠）；本机没有令牌时可直接绑定新令牌或导入已有令牌，有令牌时直接验证。

```swift
// 切换到 OTP（不发任何码），获取绑定验证渠道（maskedPhone/maskedEmail）与服务器时钟（serverTime/receivedAt → clockOffset）
let binding = try await client.selectOTPMethod()
// 绑定新令牌：用户明确确认后发送绑定验证码（短信默认，可选邮箱），再校验并取回二维码图像
let receipt = try await client.sendOTPBindingCode(channel: .phone)
let qrImage = try await client.fetchOTPBindingQRCode(code: smsCode, channel: .phone)   // JPEG Data，敏感
// 导入：二维码图像数据 或 用户粘贴的 otpauth 链接 / 学校二维码链接文本；仅内存暂存
_ = try await client.importOTP(.qrImage(qrImage))      // 或 .uri(link)
// 用户先在外部验证器保存，再输入验证器当前六位码：本地按同参数生成（±1 时隙容忍时钟偏差）核对，
// 一致后再用"当前时刻"码提交学校；只有学校接受才写入存储，失败/取消不保存、不覆盖已有令牌。
let result = try await client.confirmOTPImport(code: sixDigits)
// 之后每次：已保存令牌自动验证（每次挑战最多 3 次，超出抛 OTPVerificationError.attemptsExhausted）
let result = try await client.submitReAuthOTPCode()
// 存在状态 / 删除（与 logout 清会话分开；logout 不删除令牌）
client.otpStatus()          // .notConfigured / .configured(issuer:accountLabel:)
try client.deleteOTPSecret()
```

**存储**：默认 `KeychainOTPSecretStore`，服务名 `WUSTFoundation.OTP.auth.wust.edu.cn`，按账号隔离，`AfterFirstUnlock`，通过 iCloud 钥匙串同步，同一 Apple ID 的设备无需重新绑定；旧版本写入的仅本机记录在首次读取时尝试迁移为同步记录。切换同步设置时先写入目标记录，再删除来源记录。迁移写入失败时，仍可从来源读取 OTP；以紧凑二进制保存种子与参数，不保存完整 URI。可通过 `WUSTLoginClient(username:…, otpSecretStore:)` 注入 `OTPSecretStore` 协议实现（预览/测试用 `InMemoryOTPSecretStore`）。种子不进入源码、UserDefaults、JSON 或日志；`OTPSecret` 的 description/debug 已脱敏，诊断不记录二维码载荷与动态码。

**接口依据（公开 reAuth.js）**：`/otp/getDynamicCodeByReAuthOtp.do`（`showPhoneOrEmail=phone|email`，`errCode==1` 为成功，`data` 为冷却秒数）→ `/otp/checkDynamicCodeByReAuthOtp.do`（`checkPhoneCode`、`showPhoneOrEmail`，`errCode==1` 时 `data` 为签名）→ `/otp/getOtpToken.do`（`otpSign`，`code==1` 时 `data.otpUrl` 为 base64 JPEG 二维码）。提交走 `reAuthSubmit.do`，`reAuthType=10`、`otpCode` 六位。

**二维码载荷格式**：学校仅提供 JPEG 图像，公开脚本没有说明其文本格式。库用 Vision 解码图像后按 **fail-closed** 解析：标准 `otpauth://` 直接读取参数；非标准文本只在自身携带 `secret=/period=/digits=` 等参数时接受；否则抛 `OTPQRCodeError.unsupportedPayload`，不猜格式、不请求任何远程 URL、不执行链接中的脚本。算法参数按公开资料（数盾 OTP：30 秒、6 位）默认 SHA-1，URI 另有说明则以 URI 为准；本地六位码核对保证导入参数与用户验证器一致后才提交学校。

**已核实**：绑定二维码载荷为**标准 `otpauth://totp/<标签>?secret=<32 位 base32>&issuer=<6 字符>`**，无 digits/period/algorithm，即 RFC 6238 默认（6 位 / 30 s / HMAC-SHA1），与库默认一致（对用户提供的截图只做了结构解析：scheme/host/字段名/长度，未读取、保存或输出密钥）。TOTP 用 RFC 6238 向量验证；绑定三步与提交字段来自公开脚本。

**时钟**：选择 OTP 时，库按公开 reAuth.js 调用页面自身使用的 `POST /authserver/systemTime`（同会话、同操作门；`data.systemTime`，`yyyy-MM-dd HH:mm:ss`，固定 Asia/Shanghai），用请求起止中点估计 `OTPBindingState.clockOffset`；该接口不可用时退回 `changeReAuthType` 响应中的 `systemTime`，再不可用则 `clockOffset == nil`（使用本地时钟，App 不应声称已校时）。本地确认与提交共用该偏移，本地六位码核对与提交学校的码都基于同一修正时刻（本地核对另容忍 ±1 时隙）。页面提示手机与服务器误差超过 30 s 会失败，这由用户验证器的时钟决定，库不声称能纠正外部设备。

**互斥与取消**：`selectOTPMethod` / `sendOTPBindingCode` / `fetchOTPBindingQRCode` / `confirmOTPImport` / `submitReAuthOTPCode` 全部经过 client 的登录操作门（与密码/短信路径同一把锁），并发调用抛 `operationInProgress`；每个网络步骤前后校验挑战 id 与 generation，`logout()`/`cancelReAuthLogin()` 之后不能恢复登录；学校校验绑定码与签发二维码之间也检查取消，避免取消后继续签发。

真实绑定、发送验证码、提交 OTP 均留给用户在 Demo 联调。

## 新版手机号短信登录

```swift
let resendAfterSeconds = try await client.sendLoginSMSCode(to: phoneOrStudentID)
let result = try await client.loginWithSMSCode(smsCode)
```

手机号或学号均作为官网的接收账号提交；学号对应哪个绑定手机由学校服务器决定。先读取短信表单并完成滑块，按官网规则加密接收账号，再向 `/authserver/dynamicCode/getDynamicCode.htl` 申请一次短信。只有业务码 `success` 才确认发送，返回的可选整数为服务器给出的重发等待秒数。App 展示等待时间并由用户发起下一次发送。

提交短信码使用同一会话、`cllt=dynamicLogin` 和实际表单参数。服务器返回登录表单时，client 保留更新后的执行令牌，App 可让用户更正短信码后再次提交。重新申请短信、开始密码登录或退出时，待提交的短信会话会清理。短信码不写入日志或持久存储。

教务会话有效且学生信息页面可读取和解析后，方法返回 `.authenticated`。短信接收账号可以与初始化的登录账号使用不同形式，例如手机号和学号；返回的学生信息以学校会话为准。

短信登录协议已核对官网；自动化测试使用合成响应。真实短信收取及完整短信登录仍待账号运行确认，自动滑块的通过率不能由单测推断。

## 官方网页登录

登录成功后的 client 保留统一认证与教务 Cookie，均存放在隔离的内存 Cookie 容器中，退出时一同清除。个人中心头像可调用 `fetchStudentAvatar()`，或调用 `fetchStudentInfo(includeAvatar: true)` 通过 `StudentInfo.avatarData` 获取。个人中心会话失效会抛 `StudentAvatarError.authenticationRequired`，不自动发短信或提交密码。

App 可以保留官方 WebKit 登录入口，让用户在学校页面完成账号、短信或其他验证：

```swift
let webView = UndergraduateWebLogin.makeWebView()
webView.load(URLRequest(url: UndergraduateWebLogin.entryURL))
// 用户进入教务页面后，由 App 的按钮或页面状态处理调用：
let result = try await UndergraduateWebLogin.complete(in: webView, using: client)
```

上述 WebKit API 在 MainActor 使用。`makeWebView()` 使用临时网站数据存储。完成入口先确认当前是教务 HTTPS 页面，再获取 Cookie、检查教务会话及学生信息页面，成功后才能调用业务查询。

## 登录结果和业务查询

`WUSTLoginResult` 区分学校登录与教务会话：

| 状态 | 含义 |
|---|---|
| `.authenticated(cookie:)` | 当前 client 的教务会话已验证；Cookie 是敏感数据，不要打印 |
| `.schoolAuthenticated` | 已独立确认统一认证仍有效，教务会话尚未就绪。App 可继续开放其他业务，保留当前 client 并稍后检查教务 |
| `.loginRequired` | 当前无可用的教务会话，也没有已确认可用于本次恢复的学校会话。App 可以展示登录入口 |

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

`ensureSession()` 检查当前会话。处于 `.schoolAuthenticated` 时，会复用当前 Cookie 重试教务校验，必要时通过官方 CAS 入口尝试建立教务会话。教务会话普通过期或被业务标记失效时，如果当前会话仍有统一认证 Cookie，也会尝试一次 CAS。这个过程无需重新提交密码或验证码。明确的教务维护或服务端错误发生时，WF 通过统一认证个人中心的受保护接口确认学校会话；只有确认成功才返回 `.schoolAuthenticated`。其他网络错误、TLS 错误和未知响应向上传递。并发检查共享同一操作。

教务查询遇到 `.schoolAuthenticated` 时抛出 `WUSTLoginClientError.teachingSessionUnavailable`，App 可保留现有缓存并提示稍后重试。业务查询复用当前会话。明确的业务认证失败转换为 `WUSTLoginClientError.notAuthenticated` 并标记当前会话不可用，后续由 App 展示登录。不再进行旧 TGT 换票或自动重试整个登录流程。

已有教务会话可以通过 `withUndergraduateSession(perform:)` 执行自定义只读请求。闭包收到 Cookie 和同一 URLSession；调用方不应长期持有它们，退出或换账号后不能继续使用。Demo 的课表原始页面采集也复用此入口。

## 续期、持久化和其他站点

手机号或学号只是首次认证时的登录标识，不应作为每次业务请求或换票的必填凭据。CAS 的会话复用依赖首次认证后建立的统一认证会话：在服务器仍接受该会话时，才能静默申请业务票据。当前 client 接管会话时保留教务域、统一认证域与允许的学校父域 Cookie，可供同一 Client 中的按需 SSO 使用；这不等于后台定时换票；使用手机号也不会自动触发发短信。学校若要求重新认证或新的验证，应由 App 提示用户完成，不能承诺永久免验证码。

教务会话就绪以教务业务校验为准。统一认证 Cookie 可在同一 Client 中供按需 SSO 使用，但包尚未提供其导出导入或跨启动恢复，也没有后台定时保活。Cookie 有效时可以继续查询，失效后需重新登录；不能把本地时间或 HTTP 200 当作有效凭据证明。

图书馆、门户校车和学工第二课堂各自校验目标站点的会话，查询前不调用教务的 `ensureSession()`。教务会话失效时，这些查询仍可使用目标站点的会话或尝试 CAS SSO。第二课堂查询现在会在未认证时，复用当前 URLSession 的统一认证 Cookie，访问官方入口完成正常 CAS 重定向后重试一次；以业务 JSON 读取成功确认会话。统一认证已过期或要求交互时仍抛 `SecondClassError.authenticationRequired`，不会将教务会话判失效。调用方式不变，详见 [第二课堂](SecondClass.md)。校车查询也会在门户未认证时，通过官方 `/auth?service=…` 尝试一次 CAS SSO，并从门户 `tokenId` Cookie 初始化用户信息，随后读取卡片和解析表格；详见 [校车查询](CampusShuttle.md)。图书馆查询现也会按需使用精确的 `https://libsys.wust.edu.cn:443/meta-local/opac/cas/rosetta` service 发起 CAS SSO，并以借阅统计验证，失效最多恢复一次；详见 [图书馆](Library.md)。

## 退出和并发

```swift
try await client.logout()
```

退出会取消当前认证或检查操作、清理密码预热和待提交的短信上下文，替换内存 Cookie 容器。已退出操作的响应不能恢复旧账号会话。本地退出不会退出 Safari、其他 client 或其他设备。

登录和发送、提交短信互斥；重复操作抛 `.operationInProgress`。App 应禁用重复点击。一次界面等待取消不会直接取消其他调用者共享的检查；退出会取消该 client 的共享操作。

## 错误处理

| 错误 | App 处理 |
|---|---|
| `AuthServerCredentialError.accountFrozen` | 账号已冻结或锁定，停止自动登录和凭据回退 |
| `AuthServerCredentialError.invalidCredentials` | 独立提示账号或密码错误，由用户修改，不自动重复提交 |
| `AuthServerLoginError.invalidInput` | 检查账号、短信码或传入参数 |
| `.responseFailure(let reason)` | 区分异常站点、非 HTTP 响应、缺少地址、响应过大、编码错误、服务器时间异常及验证方式切换异常 |
| `.invalidForm`、`.invalidResponse` | 官网结构或响应变化，保留错误类别供排查 |
| `.loginNotCompleted` | 认证页面仍要求交互，不展示登录成功 |
| `.smsCodeRejected(code)` | 学校未确认发送短信；按安全业务码提示，不自动重发 |
| `.reAuthRequired(challenge)` | 需要二次验证；调用 `sendReAuthSMSCode()`/`sendReAuthWeComCode()` 与 `submitReAuthCode`，见上文 |
| `AuthServerReAuthError` | 二次验证未发送/被拒/过期/方式不可用；`.rejected(.invalidCode)` 可重试 |
| `AuthServerReAuthService.OTPBindingError` | OTP 绑定验证码未发送/错误、学校未签发二维码、无可用手机号或邮箱 |
| `WUSTLoginClient.OTPConfirmationError.localMismatch` | 用户输入的六位码与导入令牌不一致，令牌未保存 |
| `WUSTLoginClient.OTPVerificationError` | 已保存 OTP 未通过（`.attemptsExhausted` / `.rejectedByServer`），令牌保留，可回退短信 |
| `OTPImportError` / `OTPQRCodeError` | 链接或二维码不是可识别的令牌格式（`.unsupportedPayload`）、关键参数重复或畸形（`.invalidParameters`） |
| `WUSTLoginClient.OTPConfirmationError.unsupportedDigits` | 导入的令牌不是学校接受的 6 位 |
| `SliderCaptchaError` | 识别、校验或重试额度未完成；可提供官方网页登录 |
| `WUSTLoginClientError.notAuthenticated` | 展示登录入口 |
| `.studentIDMismatch` | 为兼容旧调用保留，当前客户端已取消学号比对，不再抛出此错误 |
| `URLError` | 网络问题，保留可用状态并由用户重试 |

不要打印任意完整错误、请求 URL、表单或 HTML，其中可能含票据、Cookie、个人信息。日志只记录错误类别、安全状态码和不含身份信息的数值。

## Demo 与验证范围

运行 `swift run WUSTDemo`：菜单 1 检查当前会话，2 官方网页登录，3 清除当前会话，4 新版自动密码登录，5 新版短信登录，6 官方网页滑块组件登录。`--native-login`、`--sms-login`、`--manual-slider-login` 可直接选择对应流程；`--manual-slider-preview` 无账号预览网页滑块。菜单中的全新 client 测试现在明确要求重新登录。

密码 Demo 的本地加密账密文件与 Keychain 密钥仍保留，用于反复测试新版入口；库本身不保存密码。旧 TGT 的 Keychain 适配代码已删除，既有系统钥匙串条目不由这次代码清理自动删除，也不会再读取。

菜单 4 / `--native-login` 在展示密码输入时即启动预热，输入完成后复用结果。已有本地密码时没有人工输入时间可以重叠，因此仍可能等待完整轨迹时长。测试输入期间预热时，使用 `swift run WUSTDemo --native-login --prompt-password`，或在 Xcode 的 Scheme 运行参数中加入 `--native-login` 和 `--prompt-password`；账号仍可从本地文件读取，密码会重新输入并按 Demo 原规则保存。预热及提交阶段继续写入同一份诊断文件；本地合成测试验证提前准备、剩余等待、表单刷新和取消，尚未验证预热后的线上通过率及完整登录耗时。

短信自动滑块失败时，macOS Demo 会打开官方短信页面继续。诊断日志保存在仓库外，不包含账号密码、Cookie 值或短信码。

2026-11-26 当前原生密码入口已实测 20 次：5 次完成登录及学生信息核对；55 次实际滑块校验中通过 5 次，另有一张本地判定不可靠的图在提交前排除。这是当时版本的小批样本，不代表稳定成功率。旧版已通过的 TGT/aTrust 验收不能作为新版续期或跨系统认证的证明。

回归测试使用合成页面和 URLProtocol，不连接学校，不发送真实短信，不读取真实 Keychain。算术 OCR 工具调用示例：

```swift
let answer = try VisionCaptchaSolver().solve(imageData: imageData)
```

App 的 watchOS 数据同步与未来凭据恢复规划见 [watchOS 规划](WatchOSPlan.md)；当前 Package.swift 尚未声明 watchOS 支持。


## 教务 Cookie 脱敏诊断

从初始化开始配置回调，适用于密码、短信、官方网页和手动滑块入口：

```swift
let client = try WUSTLoginClient(username: account, sessionDiagnostics: { event in
    print("[WUSTSession] stage=\(event.stage.rawValue) status=\(event.statusCode.map(String.init) ?? "-") host=\(event.host ?? "-") path=\(event.path ?? "-") cookies=\(event.cookieCount) studentCookies=\(event.studentInfoCookieCount)")
})
```

回调只携带阶段、HTTP 状态码、域名、路径、Cookie 总数与适用于学生信息地址的 Cookie 数量。状态码和地址在没有 HTTP 响应的阶段为 nil。回调不包含 Cookie 名称或值、账号、图片、HTML、URL 查询参数，也不自动打印日志。闭包可能在后台执行，App 更新界面时自行切回 MainActor。

- `authenticationResponse` 在原生认证提交的最终响应收到后发出，包含重定向后的状态码、域名和路径。完整网页登录接入不能从 WKWebView Cookie 接口取得 HTTP 状态码，以后续阶段诊断为准。
- `receivedCookies` 是认证完成交给 client 的 Cookie 快照。包接受教务域及合法学校父域 Cookie，写入新容器后再按学生信息页的实际作用域校验。
- `copiedCookies` 表示新会话的 Cookie 已写入。比较它与上一个阶段的学生信息 Cookie 数量，可定位复制或作用域问题。
- `cookieReadBeforeValidation` 在读取 Cookie 的 guard 之前发出。随后发生 cookieMissing，表示没有适用于学生信息地址的 Cookie，尚未发送 blankPage 校验请求。
- `sessionCheckRequest`、`sessionCheckResponse` 记录 blankPage 校验前后的 Cookie 状态和最终响应。
- `cookieReadAfterValidation` 在 blankPage 校验成功后、再次读取 Cookie 之前发出，可观察校验期间的清除或过期。
- `studentInfoRequest`、`studentInfoResponse` 记录学生信息请求前后状态。

只有请求前事件而没有对应响应事件时，请结合调用方捕获的网络错误类型判断，不能据此推断网络切换。相同 client 多次检查会重复出现对应阶段，分析时按一次登录操作收集日志。新增接口需更新包版本后由 App 接入，锁定在 2357fca 的 App 无法调用此回调。


### 42783d5 之后的响应与作用域诊断

真机报告的最终 200 和 receivedCookies 的 4/0，已说明失败发生在复制和后续校验之前，尚不能判断 Cookie 未下发或未被接收。学校未登录首页也可能返回 200 加 JavaScript 导航；只有后续教务会话及学生信息校验通过，client 才返回 authenticated。

新诊断沿用 sessionDiagnostics 回调，增加以下字段，App 必须显式记录它们：

- `authenticationRedirect` 记录每个原生认证提交的 HTTP 重定向。`host/path/statusCode` 属于重定向响应，`redirectHost/redirectPath` 是下一跳，两个地址均不包含查询参数。
- `setCookieHeaderPresent` 表示响应含 Set-Cookie 标头；`responseCookieScopes` 仅包含 Foundation 能从该响应解析的 Cookie 作用域，空数组也可能代表标头格式无法解析。
- `storedCookieScopes` 为当前 Cookie 容器的作用域快照。每项只有 domain、path、secure、expired、appliesToStudentInfo，不含名称、值或过期时间。
- `cookieAcceptPolicy` 是 URLSessionConfiguration 的策略标签；`storageAcceptPolicy` 是 Cookie 容器的原始枚举数值，0/1/2 分别为 always/never/onlyFromMainDocumentDomain；`httpShouldSetCookies` 表示配置是否自动处理 Cookie。诊断不修改这些策略。
- `containsScriptNavigation` 是最终认证响应是否包含脚本导航特征的布尔值，仅供诊断，不能单独判定登录成败，响应正文不会进入事件。

session 事件的 studentInfoCookieCount 直接读取真实 Cookie 容器的 cookies(for:)；receivedCookies 是数组快照，使用域名、路径边界与过期规则计算适用数量。copiedCookies 后仍保留 cookieReadBeforeValidation 和实际服务端校验。若没有可用 Cookie，新版也会先发出 copiedCookies 再在读取阶段抛错。

出现 applicable 响应 Cookie 而下一步 storedCookieScopes 没有对应域名与路径时，应查接收策略、失效清除及后续重定向。若整个响应链均未下发相关 Cookie，只能说明这次链路未建立相应会话，不推断密码错误或网络切换。父域筛选缺陷已用合成场景复现并修正；这不能证明真机 4/0 就是同一根因。


### 教务脚本导航与完整官方网页登录

公开教务入口 `https://bkjx.wust.edu.cn/jsxsd/` 在匿名访问时可以返回 HTTP 200 和指向旧 `/lyuapServer/login` 的脚本导航；该旧入口目前又通过 HTTP 重定向到新版认证页。这只说明完整浏览器登录包含脚本步骤，不能推断某次原生登录失败就是脚本导致。不要执行从响应任意提取的脚本，也不要将 .edu.cn Cookie 写入容器。

使用 `UndergraduateWebLogin.entryURL` 在用户可见的 `makeWebView()` 中从教务入口开始，用户完成学校要求的账号/短信及验证码操作，进入实际教务页面后调用 `complete(in:using:)`。库会导出该临时 WebView 的 Cookie，并再次校验教务会话及学生信息页面。此方式不会自动填密码或替用户完成人机验证。原有 `url` 常量保留给直接打开统一认证页的旧调用方，推荐改用 entryURL。Demo 菜单 2 现从 entryURL 开始完整网页登录，短信回退同样由用户在官网选择短信入口。

新 CookieScope.domainPermittedForStudentInfo 仅认可 bkjx.wust.edu.cn 与合法学校父域 wust.edu.cn。responseCookieScopes 中的 .edu.cn 代表服务端发出了该 Cookie 标头，不代表浏览器允许接收。此时 domainPermittedForStudentInfo 和 appliesToStudentInfo 都为 false。该判断是目标学校域的范围限制，并非通用公共后缀列表实现；真实容器适用数量依然直接使用 cookies(for:)。

App 原生链出现 cookieMissing 后可展示完整官方网页登录入口，不在库内偷偷创建隐藏 WebView 或重复提交凭据。完整 WebView 的 iPhone 登录结果仍需真机验收。现有数据不足以证明原生认证服务器发放的票据已被教务接受。


scriptNavigationHost/scriptNavigationPath 可记录最终响应中静态 location.href 赋值或 location.replace 字面量指向的学校地址，仅输出域名和路径。它们不包含查询参数，不执行脚本，不自动跳转，也不能证明浏览器必然执行了该导航。请 FiveEggs 将这两个字段和 domainPermittedForStudentInfo 一并加入脱敏日志，以核对真机返回的具体导航目标。


### 登录失败分类与官方网页兜底

HTTP 200 或落到教务域名不代表登录完成。库仍要求有效教务 Cookie、`blankPage.jsp` 校验以及学生信息读取通过。以下分类描述可观察到的失败阶段，不推断密码、网络或票据拒绝的根因。

| 错误 | 含义与 App 处理 |
|---|---|
| `AuthServerCredentialError.accountFrozen` | 账号已冻结或锁定，停止自动登录和凭据回退 |
| `AuthServerCredentialError.invalidCredentials` | 可信登录页明确拒绝账号或密码，提示核对输入 |
| `AuthServerLoginError.gatewayVerificationRequired` | 响应 URL 或已识别的静态导航指向官方 aTrust `/controller/v1/public/verify`，展示完整官方网页登录 |
| `AuthServerLoginError.teachingSessionNotEstablished` | 教务响应静态导航回认证域，尚未确认会话建立；不能据此断言票据被拒或密码正确 |
| `AuthServerLoginError.loginNotCompleted` | 认证仍未完成，未识别具体原因，允许官方网页登录 |
| `UndergraduateAuthServiceError.cookieStorageUnavailable` | 会话 Cookie 容器不可用 |
| `UndergraduateAuthServiceError.teachingCookieNotReceived` | 待导入的来源中没有允许的教务域 Cookie；可能未发放、未被系统接收或已不在来源容器中，要结合响应诊断区分 |
| `UndergraduateAuthServiceError.teachingCookieScopeMismatch` | 来源有教务域 Cookie，但已过期或路径不适用于学生信息页 |
| `UndergraduateAuthServiceError.cookieCopyFailed` | 来源中有适用 Cookie，复制后容器却没有适用 Cookie |
| `UndergraduateAuthServiceError.cookieMissing` | 检查现有会话时，在校验请求前读不到适用 Cookie |
| `UndergraduateAuthServiceError.cookieLostDuringValidation` | 校验请求后再读 Cookie 时已不可用 |
| `UndergraduateAuthServiceError.sessionRedirected` | 校验响应跳离预期地址 |
| `UndergraduateAuthServiceError.invalidSession` | 校验页内容显示会话未通过 |
| `unexpectedStatusCode` / `invalidResponse` / `invalidEncoding` | HTTP、响应结构或编码异常，不归为凭据错误 |
| `URLError` / `CancellationError` | 保留原始网络错误或取消，不转成密码错误 |

`ensureSession()` 教务会话失效后，如果没有可用于恢复的学校 Cookie，或恢复时学校要求重新认证，则返回 `.loginRequired`。登录或导入过程中，如果可通过个人中心确认学校会话，则按上文返回 `.schoolAuthenticated`；其他失败保留对应错误。aTrust 要求验证时保留 `gatewayVerificationRequired`，供 App 展示网页登录，不静默反复提交密码。

`AuthServerLoginError` 和 `UndergraduateAuthServiceError` 实现 `LocalizedError`，可用 `error.localizedDescription` 展示固定提示。短信服务返回的原始业务码不插入该提示。

App 捕获 `gatewayVerificationRequired` 后，应显示用户可见的 `UndergraduateWebLogin.makeWebView()`，从 `UndergraduateWebLogin.entryURL` 开始全新的官方流程；用户完成学校验证后调用 `UndergraduateWebLogin.complete(in:using:)` 导入并校验。不要重放失败响应中的带签名 URL，也不要隐藏 WebView 自动过验证。

诊断支持 `location.href` / `location.replace` / `location.assign` 的静态字符串，及同一脚本中单次声明并赋字面量后用于导航的变量（如 `locationUrl`）。只返回已识别的 HTTPS 学校域名与路径，不执行 JavaScript，也不保证浏览器一定执行该语句。动态表达式或不能识别的脚本不猜测；普通脚本不作为 aTrust 根因证据。

诊断事件不保存任何正文。已识别目标也不保存查询参数、片段或凭据。诊断仍不放宽 Cookie 域、TLS 或会话校验策略。

已有真机反馈中的 VPN/蜂窝与原生/网页入口同时变化，不能确认网络切换是根因，需同一入口做单变量对照。合成测试通过也不等于真机原生登录已经修复。


### 默认 IPv4 与 IPv6 开关

教务的 IPv4 与 IPv6 入口行为不同，`WUSTLoginClient` 现默认使用 IPv4 建立原生登录及后续业务会话：

```swift
let client = try WUSTLoginClient(username: account)

// 允许 IPv6：交回系统选择 IPv4/IPv6，不强制使用 IPv6。
let dualStackClient = try WUSTLoginClient(username: account, allowsIPv6: true)
```

开关固定于 Client 创建时；切换时新建 Client 并正常登录。此策略覆盖该 Client 创建的全部会话，包括预取、滑块、短信、密码登录、Cookie 导入校验及各业务请求。外部自行传入底层 Service 的 URLSession、独立洗衣机会话和 WKWebView 不受这个 Client 开关控制。

实现使用仅监听 `127.0.0.1` 随机端口的包内 CONNECT 转发，仅接受 `wust.edu.cn` 及其子域、超星收件箱与登录指定主机（见 `ChaoxingInbox.hosts`）的 HTTPS 443。远端连接以域名交给 Network.framework 动态解析，明确要求 `.v4`；没有固定学校 IP，没有改写请求 URL、Host、SNI 或证书信任。URLSession 仍处理端到端 TLS、HTTP、重定向和 Cookie。iOS 17+/macOS 14+ 使用公开 `proxyConfigurations`，明确禁用直连回退；较早 iOS 使用会话代理字典。

每个 Client 持有自己的回环转发层，销毁时关闭；不修改系统代理、系统 DNS、全局 IPv6，也不监听局域网。IPv4 模式会为本 Client 配置直连转发，无法与调用方的自定义会话代理同时启用；冲突时抛出 `WUSTNetworkError.conflictingProxyConfiguration`，不会静默覆盖。需要保留自定义/系统代理选路时，设置 `allowsIPv6: true`。

macOS App 若启用了 App Sandbox，需要同时具备 `com.apple.security.network.client` 与 `com.apple.security.network.server`（仅用于回环监听）；启动失败抛出 `WUSTNetworkError.ipv4TransportUnavailable`。iOS 继续使用正常网络权限。纯 IPv6 网络下禁用 IPv6可能无法连接，调用方可显式开启上述开关。

临时的 transport metrics、IP 地址族探测、匿名传输日志及 `bodyPreview` 兼容属性已移除。保留基础脱敏会话诊断、错误分类、会话校验与官方网页登录兜底。

## 通行密钥（学校“生物识别登录”）

`loginWithPasskey(binding:authenticate:)` 接入学校 `fido.js` 的真实链路：获取登录表单和同会话挑战 → 调用宿主提供的 WebAuthn 认证器 → POST `cllt=fidoLogin` 表单 → 原有教务会话及账号校验。私钥始终由认证器管理，协议层只交换挑战和签名，不获取或导出私钥，也不会用本地 Face ID 解锁代替学校验证。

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

此示例中的 `existingSchoolBinding` 和 `authenticator` 由宿主提供，不是 WF 的全局对象。学校浏览器绑定标识分别对应官方来源 localStorage 的 `anonbiometricsu` / `anonbiometricsd`；它们不是私钥，且前者不应擅自用学号代替。WF 不读取 Safari 数据；该登录接口本身不新建或覆盖学校通行密钥。绑定可由下文的原生登记 API 获取，也可由用户在学校官方页面登记后提供。

回调接收 `AuthServerPasskeyRequest`，返回 `AuthServerPasskeyAssertion`（credentialID、authenticatorData、clientDataJSON、signature 和可选 userHandle）。WF 检查挑战、官方 origin、RP、凭证范围及用户存在/验证标志；学校负责验证签名、凭证归属和重放。取消可传播 `CancellationError`；整个过程复用登录操作门，退出后不会采用迟到结果。若学校仍要求二次验证，抛出原有 `reAuthRequired`，在同一 client 继续 OTP / 短信 / 企业微信；本机 OTP 可用时仍优先尝试。

**Apple 接入限制**：上述协议回调不授予宿主使用学校域名凭据的权限。Apple 原生 AuthenticationServices 和普通 WKWebView 使用学校通行密钥仍要求学校域名的 `webcredentials` 关联授权。仅在 App 中添加 entitlement、转发 challenge 或修改 origin 不能代替学校授权。学校未授权五颗蛋前，不能把本接口宣传为已经可用的原生 Face ID / Touch ID 登录，也不能宣称后台静默验证；可由用户在 Safari 官方来源使用现有通行密钥，但 Safari 的 Cookie 不会因此自动成为 App 会话。

协议来源：学校公开的 `/authserver/wustTheme/static/web/js/fido.js?v=20260821.152009`，`startAssertion` 和 `finishAssertion`。协议构造和输入校验有自动化测试；下述本机认证器另有用户手动联调结果。Apple 要求见 [Supporting passkeys](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys)。

### 本机设备密钥（实验）

`LocalPasskeyAuthenticator` 使用 Secure Enclave P-256 私钥，私钥不可导出，不进入 Apple「密码」App。
仅接受学校 RP（`auth.wust.edu.cn` / `wust.edu.cn`），origin 固定为学校官方 HTTPS 来源；
签名必须匹配 `allowCredentials`。暂不支持 resident/discoverable credential、备份同步或硬件 attestation，注册使用 `none` attestation。

认证器和 `LocalPasskeyWebLogin` 通过 `verificationMode` 选择两种模式：

- `.system`（默认）：密钥设置 `.userPresence` / `.privateKeyUsage`，每次创建或签名都调用系统身份验证。
- `.silentExperiment`：新密钥仅设置 `.privateKeyUsage`，禁止系统验证弹窗。注册响应 UP=1、UV=0；登录签名声明 UP=1、UV=1，**但实际没有进行用户验证，不符合 WebAuthn 对验证标志的语义**。这是显式开启的学校兼容性实验，不是 Apple 系统通行密钥或合规验证实现。

2026-12-04 用户实测：无验证且 UP/UV 均为 0 的登录被拒绝；静默签名声明 UP/UV 均为 1 后可登录。
该结果只证明当时学校接受了此实验签名，不证明 App Store 审核通过，也不保证其他账户或后续学校版本接受。
既有受 `.userPresence` 保护的私钥不会被修改；静默模式遇到这些密钥会失败，需要用户另外登记实验设备。

`LocalPasskeyWebLogin` 在独立、临时 WKWebView 内承载学校官方页面，只桥接官方主框架的 WebAuthn 请求，
不接触 Safari 的凭据或 Cookie。用户自行登录、完成二次验证并确认注册；学校原有注册表单负责提交，
网页保存绑定标识。`openFreshLogin()` 只清除本实验的 Cookie，保留当前 WebView 的绑定标识，便于排除 SSO 缓存。
关闭 WebView 后这些临时网页数据不保留；宿主需要另外管理自己的绑定持久化。

macOS Demo：

```sh
swift run WUSTDemo --local-passkey          # 系统验证
swift run WUSTDemo --local-passkey-silent   # 显式开启静默实验
```

在学校页面登记设备后，点击「清除实验会话并测试登录」。关闭窗口会取消正在进行的请求与系统验证。
Demo 仅显示脱敏进度，不写入固定路径的诊断文件，也不在启动时创建硬件自检密钥。

宿主须正确配置代码签名、provisioning profile 和钥匙串访问组；缺少授权时可能返回 `errSecMissingEntitlement`（-34018）。
iOS 宿主还需配置 `NSFaceIDUsageDescription`。密钥绑定于宿主的系统身份，独立 Demo 的密钥不能假定可被其他 App 使用。

网页与 HTTP `startAssertion` / `fidoLogin` 请求的原始 `User-Agent` 均为 `FiveEggs`。
学校列表的“设备UA”可能是解析后的展示信息；用户实测显示 `unknown unknown`，不代表原始请求头是该字符串，
也不能保证修改请求头会更新已经登记的设备条目。

### 原生自动登记设备密钥

`WUSTLoginClient.makePasskeyRegistration(deviceName:)` 从已登录 client 创建独立的 `AuthServerPasskeyRegistration`。
该流程直接调用学校个人中心接口，无需宿主展示网页、点击新增设备或读取网页 localStorage。
用户点击 App 的登记入口即可授权本次登记；系统身份验证仍由用户本人完成，短信/邮箱验证码及图片验证码仍由用户输入。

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

个人中心的身份复核与登录时的 `pendingReAuthChallenge` 是不同协议，不应混用。
`register(using:)` 先检查是否需要复核，且仅在学校的 `recheckApproach` 实际提供 OTP 时，
使用创建 client 时注入的、当前账号已确认的 `OTPSecretStore`，按个人中心服务器时间生成一次 TOTP。
本机没有令牌、令牌不可读或学校拒绝该口令时，返回原生挑战，保留令牌，不重复静默尝试。
`automaticOTPRejected` 仅在学校确实拒绝了自动 OTP 时为 true。2026-12-04 只读实测该账号的个人中心复核仅提供 `email,phone`；不能将登录支持 OTP 推断为登记也支持 OTP。

短信或邮箱验证码：

```swift
let receipt = try await registration.sendVerificationCode(method: .phone, challengeID: challenge.id)
// 展示 receipt.resendAfterSeconds，等待用户输入；不会自动发送短信或邮箱验证码。
try await registration.submitVerification(method: .phone, code: userCode, challengeID: challenge.id)
// 同一个对象继续；验证成功后自动获取新注册挑战、创建密钥并完成登记。
let resumed = try await registration.register(using: authenticator)
```

`method` 还支持 `.email`、`.otp`。学校若提供 `.password`，先调用
`fetchPasswordCaptcha(challengeID:)` 获取图片字节，在原生 UI 收集用户当前密码与图片验证码，
再调用 `submitVerification(method: .password, code: captcha, password: password, challengeID:)`。
密码使用个人中心 Cookie `WIS_PER_ENC` 对应的官方 AES-CBC 规则加密，不做明文回退；库不识别或自动填写图片验证码。
过时的 challenge ID、未提供的验证方式、会话失效和业务拒绝均返回独立错误；验证码错误后可继续使用原挑战重试。
未知的学校验证方式通过 `unsupportedMethods` 返回，不能被误认为已验证。

协议来源为[官方个人中心脚本](https://auth.wust.edu.cn/personalInfo/personCenter/js/index.d0da80ad.js)的设备管理与 `SecurityCheckDialog`：

- `GET /personalInfo/personCenter/index.html` 建立个人中心服务会话；随后请求携带该会话的 `refererToken`、XSRF 头及 `FiveEggs` UA。
- `GET /personalInfo/common/isUserRecheckNecessary`：`0` 表示已完成复核；实测 `2106010002` 表示需要复核。
- `POST /personalInfo/common/recheckApproach` 返回 `datas.approachName`；`accountSecurity/accountSetting` 提供绑定提示，库只向 UI 返回脱敏值。
- `POST /personalInfo/common/getSign` 的 `type=1/2` 对应手机/邮箱；随后分别调用 `sendReAuthPhoneDynamicCode` / `sendReauthEmailCode`。
- `POST /personalInfo/common/recheckUserInfo` 提交 `reauthType`、`captcha`，密码方式另加加密的 `password`。
- `POST /personalInfo/accountSecurity/startRegister` 获取 `datas.request` 中的一次性注册参数。
- `POST /personalInfo/accountSecurity/finishRegister` 提交 `deviceName`、`anonbiometricsd=null` 及 JSON 字符串 `response`；后者包含 `requestId`、`credential`、`sessionToken`。不覆盖已登记设备。
- 只有 `code=0` 且 `datas.result`、`datas.anonbiometricsd` 完整时才返回 `.registered`；这两个字段分别构成登录 binding 的 `userID`、`deviceID`，不使用学号替代。

同一流程不允许并发操作。取消调用方 Task 或 `await registration.cancel()` 会取消正在进行的操作；
原 client 退出或更换会话后，此流程也会失效。默认认证器在学校明确拒绝登记、提交前取消或本地响应校验失败时清理本次候选密钥，
不会触碰其他密钥。`LocalPasskeyAuthenticator.removeCredential(id:)` 仅删除宿主自己的本机密钥，不调用学校的删除接口。
使用通用 `register(createCredential:discardCredential:)` 时，宿主应提供对应的本地清理回调。

如果 finish 请求发出后断网、取消或收到不完整的成功响应，学校可能已经登记成功：
返回 `PasskeyRegistrationError.completionUncertain`、保留本机密钥，并禁止同一对象再次创建或提交设备。
App 应提示核对学校设备记录，不能自动重新登记。成功对象再次调用 `register` 则返回原结果，不会创建重复设备。

验证范围：官方静态脚本、已登录个人中心的复核配置及服务器时间已只读核对；自动化测试使用合成响应覆盖原生注册、验证码续接、OTP、Cookie/CSRF、取消、账号会话失效与不确定提交。
新的原生自动登记链路尚未以真实账号提交新设备；不能把合成测试或之前网页实验的成功当作此次原生链路已通过实测。

### 下游对齐：学校认证与教务可用性

- 使用 `result.isSignedIn` 判断学校认证是否完成；`result.isTeachingReady` 仅表示教务已可用。密码、短信、通行密钥及二次验证均遵循同一语义。
- `makePasskeyRegistration(deviceName:)` 使用已确认的学校会话，不再将教务可用性作为登记前提。
- `withSchoolSession` 可读取已登录 client 的学校 Cookie 快照或访问独立站点，不主动探测或恢复教务；请求本身仍须校验站点响应。新 client 或退出后的 client 不能调用。
- `withUndergraduateSession` 继续要求可用教务会话；下游不能将 `teachingSessionUnavailable` 改写为密码错误或清空学校会话。
- 首次登录若还不能取得真实学号，应保留已成功的 client，恢复后重试读取资料，不能把手机号作为学号或重复发送验证码。已有、按账号隔离的学生资料可用于维护期间显示。
- 认证器仍默认 `.system`。下游显式登记 `.silentExperiment` 时应按账号保存模式；旧密钥不自动转为静默密钥，私钥不导出。短信和邮箱发送始终由用户主动触发。

### App 来源与密钥移除

宿主在 `makePasskeyRegistration(deviceName:applicationName:)` 和
`loginWithPasskey(binding:applicationName:authenticate:)` 传入 `applicationName: "FiveEggs"`。
名称为 1–128 字节可打印 ASCII；WF 默认名称为 WUSTFoundation，不再写死 FiveEggs。
WF 为每个登记/移除流程或登录操作生成包含 `AppName/随机UUID` 的平台兼容 UA，同一流程内保持一致。
UA 仅用于区分来源，不是鉴权或归属证明。

保留 `.registered` 返回的 binding 与 credentialID。需要撤销时，用已登录 client 创建上述
flow，调用 `flow.remove(binding: savedBinding)`；返回 `.verificationRequired` 时沿用
`sendVerificationCode` / `submitVerification`，再调用 remove。不会自动发送短信/邮件。
删除协议来自学校官方 personCenter 脚本：POST `/personalInfo/accountSecurity/deleteDevice`，
先查询 `queryAllDevices`，仅匹配已保存的 deviceID；JSON 为 `id=deviceID`、`response=该设备行的userId`。登录 binding.userID 不是此处的 userId，不得混用。仅删除传入的已保存登记，不扫描 UA 或批量删除。
只有返回 `.removed` 后才使用 `LocalPasskeyAuthenticator.removeCredential(id:)` 清除本机私钥和关联。
失败、取消、响应不确定时保留本机记录；不要自动重发删除。旧记录没有 credentialID 时只能撤销学校登记和关联，不能声称已清除私钥。

### 移除流程隔离与 UA 显示

删除请使用 `makePasskeyRemoval(applicationName:)`。该工厂创建只允许移除的 flow；
对它调用 register 会在任何网络请求/私钥创建前抛出 invalidOperation。
App 应以 `.sheet(item:)` 的操作枚举绑定登记和移除，避免分离的展示 Bool 与操作 Bool 读取旧值。
HTTP UA 使用平台兼容前缀加 `AppName/随机UUID`，同一流程内固定；
学校列表的 ua 字段由服务器解析，不保证展示 HTTP UA 原文。
登记设备名附带 App 名称与同一 UUID 的后 12 位，长度不超过 64 字符，便于在列表中区分登记。

### 验证成功后的请求顺序与失败定位

与官方页面一致，移除流程先 queryAllDevices 锁定目标，再检查/完成 recheck。
submitVerification 成功后不再调用 isUserRecheckNecessary 或 queryAllDevices，直接 deleteDevice。
目标在同一 flow 内固定，不能用 A 设备的待验证挑战改删 B；成功移除后重复调用只返回 removed，不重发删除。
业务拒绝以 `requestRejected(endpoint:code:)` 报告，保留实际接口路径及安全业务码，
不包含验证码、密码、Cookie 或用户标识。服务端原因仅在过滤 HTML、URL、输入值和连续标识文本后展示。验证码失败与后续删除失败可据此区分。
该顺序来自官方前端；尚未用真实学校响应证实它是否解决某次 -1。

### 原生个人中心初始化

官方 `/authserver/wustTheme/static/common/common-header.js` 的 generateFingerPrint / setBFP
会 GET `/authserver/bfp/info?bfp=...`，由响应设置 MULTIFACTOR_BROWSER_FINGERPRINT Cookie。
原生 HTTP 不执行该 JS，因此 WF 在缺少 Cookie 时补此握手，使用随机 32 位十六进制 App 标识，
不读取 Safari 指纹或采集画布/硬件信息。该接口在真实匿名 authserver 会话中验证为 HTTP 200、空 body、Set-Cookie；不能按 JSON 解析。
随后加载个人中心页面并执行官方路由守卫的 `/common/getUserConf`，才允许查询设备和进入验证。
初始化失败会停止流程，不发送设备登记或删除请求。

只读现场对照：已有 Safari 学校会话的 queryAllDevices 返回 code=0；去掉 refererToken 仍为 0；
完全无 Cookie 时返回 2106040302，不是 -1。尚无真实 iPhone 响应证明 -1 的根因，不能把这一初始化补全表述为已实测修复。

### 真实配置响应大小

2026-12-04 在现有 Safari 学校会话中按 WF 顺序只读复现：个人中心 HTML 为 4,664 字符，
getUserConf 为 2,232,903 字符、code=0、datas 为对象；queryAllDevices 为 559 字符、code=0、datas 为数组。
设备 id/userId 均为非空字符串。没有输出原始配置或用户标识，也没有执行删除。
原来的普通 JSON 1 MB 限制会拒绝这份正常配置，导致初始化后报 invalidResponse。
现仅将 getUserConf 的限制提高到 8 MB，其他普通 JSON 仍为 1 MB、验证码图片仍为 2 MB。
回归以合成 2.3 MB 配置验证移除链路能继续，并保留超过 8 MB 时停止操作的检查。

### 网页已撤销后的本机收尾

真实浏览器验收已在用户明确确认并提供邮件验证码后，撤销添加时间 2026-12-04 18:36:48 的误新增登记。
官方页面提示操作成功；切换页面重新加载设备列表后，该条消失，另外两条保留。该结果证明官方网页撤销成功，不冒充 App 实机验收。
当完整设备列表已确认指定 deviceID 不存在时，remove 返回 removed 以允许 App 清理已失效的本机关联，
不会发送新的删除、登记或验证码请求。分页达到上限而尚未确认列表结束时，不能把未找到当成已撤销。

## 找回密码

每次找回创建一个 `AuthServerPasswordRecovery`。通过 `loadCaptcha()` 取图并交给用户填写，再调用 `identifyAccount(_:captcha:answer:)` 获取学校可用的找回方式。每次刷图都使用新返回的 `Captcha`，一张图只提交一次。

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

### 可选信任当前设备

二次验证提交接口新增 `trustDevice: Bool = false`。下游应在用户选择信任设备时传入 `true`：

```swift
let result = try await client.submitReAuthCode(code, trustDevice: userChoseTrust)
// 使用已保存的 OTP
let otpResult = try await client.submitReAuthOTPCode(trustDevice: userChoseTrust)
```

`confirmOTPImport(code:trustDevice:)` 和底层 `AuthServerReAuthService.submit(_:for:using:trustDevice:sessionDiagnostics:)` 也支持该参数。
自动 OTP 恢复使用默认值。每次验证码提交均显式传递学校的 `skipTmpReAuth`，默认值为 `false`。

client 的 `deviceIdentifier` 为当前安装、当前账号使用的 32 位十六进制设备标识，初始化时默认生成。
宿主可安全保存该值，下次创建 client 时通过 `deviceIdentifier:` 传回，以保持同一个学校浏览器指纹。
不要在不同账号、设备间共享该值。它通过学校的 `MULTIFACTOR_BROWSER_FINGERPRINT` Cookie 随隔离会话发送，登记时仍需完成有效的二次验证。

学校官网已接受 Safari 的信任登记，重复登记后列表仍只有一条 Safari 记录。
实际后续登录仍曾触发校外多因子校验。该接口请求学校信任当前设备，是否免二次验证由学校判断。

### 个人中心会话续登

昵称、头像和身份码可分别调用 `fetchStudentNickname(renewSession:)`、`fetchStudentAvatar(renewSession:)` 和 `fetchIdentityQRCode(sceneID:renewSession:)`。原有无回调接口仍可直接使用。入口页以普通网页请求访问，业务接口保留异步请求头。个人中心与统一认证同域，必须核对服务路径，不能把登录页当作已登录。

只读查询明确要求认证时，WF 最多调用一次回调，传入 `SchoolLoginDestination.personalCenter`。宿主按用户授权选择登录方式，核对账号并返回客户端。并发查询应合并续登，冻结时立即停止。HTTP 403、未知跳转、网络错误和解析错误不触发该回调。身份码只允许在准备阶段续登，发码 POST 不自动重放。头像缺失仍返回 nil。
