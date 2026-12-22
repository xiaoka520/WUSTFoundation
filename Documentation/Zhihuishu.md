# 智慧树登录

登录成功后，可使用同一个客户端查询[共享课和翻转课的作业与考试](ZhihuishuCourseTasks.md)。

## 学校统一认证（推荐）

已有武科大学校会话时，使用学校应用中心的「智慧树」入口。仅学校 CAS 请求使用学校会话，智慧树使用独立的临时会话。无需向智慧树提交学校密码，也无需启动智慧树验证码组件。

```swift
// school 是已登录的 WUSTLoginClient
let client = try await school.loginZhihuishu()
let tasks = try await client.fetchCourseTasks()
let snapshot = try await client.sessionSnapshot()
```

WF 校验学校回调地址、智慧树绑定的武科大学号和最终登录状态。已绑定手机或微信的账号可走这条路径。需要补充绑定、账号锁定或未找到匹配学号时，交由用户在官方页面核实。学校返回登录表单时请恢复学校会话。失败不会自动改用密码登录。

应用可先恢复按账号隔离的智慧树快照，确认失效后再调用学校登录。切换学校账号时退出旧智慧树客户端。WUSTDemo 学校登录后选 16 可只读验证课程和任务。

## 原生学号自动登录（macOS、iOS、iPadOS）

macOS、iOS 和 iPadOS 的原生登录表单现在点击登录后自动处理验证码，不展示手动滑块。底层也可直接调用：

```swift
let client = try ZhihuishuClient(studentID: studentID)
try await client.loginAutomatically(password: password, hasAcceptedTerms: true)
// 方法返回时，智慧树登录状态接口已经明确确认 rt 为 true。
// 保留 client 继续发起业务请求，可再将 sessionSnapshot() 存入钥匙串。
```

`hasAcceptedTerms` 表示 App 已事先取得用户对智慧树协议及提交凭据的确认，不能为了调用接口随意填 true。自动流程在 macOS 需要主线程 AppKit 事件循环（Demo 已提供），在 iOS/iPadOS 需要 App 处于前台且有活动窗口。在临时后台 WebView 中完成官方验证，再通过独立 URLSession 提交凭据、完成学校选择和 passport SSO、核验登录状态。调用方不需要按首次或续期选择不同的密码登录路径；已有会话仍可使用静默恢复避免重新提交密码。

验证码失败不会提交密码，也不循环重试密码。账号补充验证、凭据错误、取消和网络异常直接传出；自动验证期间退出会使返回的旧验证码失效，阻止其继续提交密码。自动验证码实现支持 macOS、iOS 和 iPadOS；visionOS 仍保留官方交互组件。macOS 已有连续两张匿名验证码校验成功和合成登录流程测试，iOS/iPadOS 的真实设备校验与完整真实账号登录尚未验收。这里的静默是指不弹出验证码界面，不表示 iOS 可在系统挂起 App 后继续执行登录。

## 原生入口

`ZhihuishuLoginView` 提供 SwiftUI 学号、密码、协议确认、登录进度与错误提示。账号密码由 `ZhihuishuClient` 使用独立 URLSession 提交，界面不加载完整登录页，也不把账号密码写入 WebView。

```swift
import SwiftUI
import WUSTFoundation

struct ZhihuishuLoginSheet: View {
    @Binding var signedInClient: ZhihuishuClient?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZhihuishuLoginView(onSignedIn: { client in
            signedInClient = client
            dismiss()
        }, onCancel: { dismiss() })
    }
}
```

可传入 `studentID:`、`password:` 作为原生输入框的初始值。iOS、iPadOS 和 macOS 的表单提供单独的「手动验证」按钮。传入 `manualOnly: true` 时，唯一的提交按钮会打开官方交互验证。传入 `lockStudentID: true` 时，学号只读，提交使用调用方指定的学号，空学号无法提交。密码仍可更正。两项默认均为 false。

绑定当前学校账号时，切换账号应关闭旧表单，使用新账号重新创建视图，避免沿用密码和协议确认状态。

```swift
ZhihuishuLoginView(studentID: studentID, password: password,
                   lockStudentID: true, manualOnly: true,
                   onSignedIn: onSignedIn, onCancel: onCancel)
    .id(studentID)
```


正常登录跳过 `getAllSchool`。仅当学号登录返回明确的学校编号错误提示时才查询一次列表。必须恰好匹配一个“武汉科技大学”，且编号为正、与原编号不同。自动登录重新获取一次验证码，手动调用者收到 `schoolChanged` 后应保留同一客户端，用新的验证码再次调用 `login`。第二次提交不再查表。仅在 `isLogin` 确认成功后将新编号保存到应用的 UserDefaults。凭据错误、其他验证要求、网络异常和无法识别的拒绝均不触发回退。学校编号失效提示仅经模拟响应测试，未通过真实失效账号验证。

底层顺序是：使用已确认的武汉科技大学编号（默认 `843`） → 按官方请求拦截器规则 AES-CBC/PKCS7 加密学号、密码、学校 ID 和验证结果 → `/zhsuser/login/code` → 按响应中的会话标识确认学校（如提供） → 使用响应中的一次性密码完成 passport SSO → `/zhsuser/login/isLogin`。只有最后一个接口明确返回 `rt: true` 才调用 `onSignedIn`。业务成功码是 `1`，HTTP 200 本身不代表成功。

### 会话与错误

App 必须保留回调中的 `ZhihuishuClient`，否则其独立会话会释放。使用 `try await client.isLoggedIn()` 检查登录状态；若已有低层业务请求，可通过 `withAuthenticatedSession(perform:)` 复用已验证的 URLSession，闭包不要长期保存它。调用 `await client.logout()` 清除该对象的本地会话并取消进行中的请求；不代表退出 Safari 或其他设备。支持导出会话快照并在下次启动时静默恢复；快照的安全存储由 App 负责。状态检查和恢复不会自动提交密码或申请短信。

### 静默恢复

首次成功登录后，调用 `sessionSnapshot()`，使用 `JSONEncoder` 编码并保存到 App 的钥匙串。下次启动解码并调用 `restoreSession(_:)`：

```swift
let client = try ZhihuishuClient(studentID: studentID)
let snapshot = try JSONDecoder().decode(ZhihuishuSessionSnapshot.self, from: keychainData)
if try await client.restoreSession(snapshot) {
    // 保留 client，继续通过 withAuthenticatedSession 请求业务数据。
} else {
    // 会话无效，进入原生登录及官方验证流程。
}

// 成功登录后更新钥匙串中的快照：
let updatedData = try JSONEncoder().encode(try await client.sessionSnapshot())
```

快照等同登录凭据，不得写入普通配置、日志或仓库。按 `studentID` 隔离存储；这个字段只提供本地账号绑定，不是服务端身份校验。退出账号时由 App 删除钥匙串记录，再调用 `logout()`。

恢复使用独立候选会话，过滤失效或非智慧树域 Cookie，并请求 `/zhsuser/login/isLogin`。只有 `rt: true` 才接管；`false` 表示需要重新登录。网络错误直接抛出，App 应保留已存快照供下次重试。恢复不会导入学校 CAS Cookie，也不会提交学号、密码或验证码。跨启动携带原会话 Cookie 不保证服务器仍接受它，最终以状态检查为准。


错误统一为 `ZhihuishuLoginError`，与学校认证错误分开：

| 错误 | 处理 |
| --- | --- |
| `invalidCredentials` | 学号或密码被拒绝，让用户修改后重新验证，不自动重试密码 |
| `termsNotAccepted` | 先由用户确认协议 |
| `verificationExpired` | 重新展示官方验证组件 |
| `additionalVerificationRequired` | 账号补充信息、密码更新、异地验证等流程转到官方入口，不当作已登录 |
| `rejected(code)` | 保留安全业务码提示，未知业务错误不推断为密码错误 |
| `invalidResponse` / `unexpectedStatusCode` | 协议变化或服务异常，可重试或使用官方入口 |
| `URLError` / `CancellationError` | 网络或取消；不重复提交凭据 |

取消组件、关闭原生表单或离开页面会取消本次原生任务并清理临时会话。已成功返回的会话由 App 接管，不会因为关闭成功页面而失效。账号需要特殊处理时，原生界面有智慧树官网链接；浏览器中的处理结果不会自动导入这个 HTTP 会话。原有 `ZhihuishuLogin` 完整网页入口仍保留，可由 App 明确选择备用流程。

## 自动验证原型（实验，已有匿名校验成功）

定位算法独立放在 `Zhihuishu/ZhihuishuEdgeCaptchaSolver.swift`。它对不透明区域内的中心差分梯度强度做归一化相关性匹配，减少明暗反转的影响；阈值仍属于实验参数，未用真实样本校准。智慧树原型调用此算法，学校认证继续调用原 `SliderCaptchaSolver`。新增测试独立放在 `ZhihuishuEdgeCaptchaSolverTests.swift`，合成明暗反转样本中，旧灰度算法拒绝，而边缘算法定位到预设位置；这只证明该合成场景，不代表真实易盾通过率。

`ZhihuishuAutomaticCaptcha` 是 macOS、iOS、iPadOS 实验接口，在临时 WKWebView 中加载官方易盾 SDK；macOS 使用屏幕外窗口，iOS/iPadOS 使用前台活动窗口中的屏幕外承载视图，沿用智慧树当前公开配置的 captchaId，尝试读取拼图图片，通过本地相关性定位驱动滑块。仅接受同一页面、主框架、HTTPS 智慧树来源、匹配 nonce 的官方成功回调；图片定位或完成拖动都不视为验证成功。每次只处理一张挑战，30 秒超时，不自动轮询重试，不读取账号密码。

匿名诊断入口：

```sh
swift run WUSTDemo --zhihuishu-auto-captcha
```

这是独立试验入口，位于 Demo 读取凭据之前。macOS、iOS 和 iPadOS 的 `ZhihuishuLoginView` 已接入自动流程，visionOS 继续使用官方交互组件。原型的本地编译和取消测试通过。初期运行发现弹出模式中的图片渲染尺寸为零，改为 SDK 嵌入模式后可读取图片；后台 JavaScript 定时器也曾停在拖动起点，现由 Swift 以实际等待调度鼠标事件。

匿名试验曾走到 `waitingForVerification`，官方 SDK 返回错误回调，没有取得有效验证结果；后一次新挑战在 `loadingImages` 阶段失败。这是位置反馈修正前的失败记录。当前版本已取得下述匿名成功结果，但图像获取、合成鼠标事件和 SDK 校验仍可能失败，未形成稳定通过率保证。

`stage` 与 `loadDiagnostic` 只包含阶段、SDK 是否加载、元素布局信息和可用的数字错误码，不包含验证码令牌、Cookie、图片 URL 或图片内容。

慢速匿名试验记录到约 1756 毫秒的拖动，鼠标请求位移 73.75 像素时，滑块实际移动 73 像素、拼图实际移动 64.5 像素，官方 SDK 返回错误码 300。这证明该组件的拼图位移与指针位移存在差别，不能据错误码直接判断是速度或定位造成拒绝。后续探测记录到鼠标移动 20 像素时拼图移动 11.5 像素，提示还可能存在起始偏移。原型现在先在同一次拖动中做两次小幅探测，按两点拟合位移比例和偏移，再换算剩余鼠标位移；64 次移动至少等待约 1.6 秒，并记录实际耗时。校准、执行拖动或本地测试通过都不代表官方校验通过。

进一步实测发现仅根据早期两点比例外推仍会偏移。现采用探测位置的偏移估计作为起点，并在松手前读取拼图的实际渲染位置，最多做四轮小幅反馈修正；残差不超过 0.75 CSS 像素才松手。2026-12-12 的连续两次全新匿名挑战中，该版本均收到了官方 SDK 携带非空 validate 的成功回调，两个 Demo 进程均以退出码 0 结束。没有提交账号密码，因此证明的是本次验证码通过，不是账号登录成功，也不构成稳定通过率保证。此前各轮加载、匹配及校验失败仍是现存可靠性问题。

## macOS Demo

- `swift run WUSTDemo --zhihuishu-preview`：打开空白原生表单，不读取本地账号密码文件，不主动提交。
- `swift run WUSTDemo --zhihuishu-login`：打开原生表单，预填 Demo 已保存的账号密码；没有保存时直接在表单中输入，不另弹出密码输入框。
- 追加 `--prompt-password`：密码框保持空白，其他流程不变。

Demo 验证登录成功后关闭窗口并清理本次智慧树会话。下游 App 若要继续请求业务数据，应按上面的回调示例持有 client。

## 验证范围

已匿名读取当前官方登录脚本和学校列表，核对学校 ID、加密规则、学号登录与一次性密码跳转，以及登录状态检查。已有合成响应测试覆盖协议确认、过期和重复验证码、凭据错误、特殊验证、实际登录状态确认与取消；合成响应只验证本地流程。真实账号登录和课程读取仍待端到端验收。

## 保留的完整网页入口


`ZhihuishuLogin` 在主线程创建独立的临时 WebKit 会话，打开[智慧树登录中心](https://login.zhihuishu.com/?origin=zhs)。它切换到学号登录，选中武汉科技大学，确认选校结果后才填写学号和密码。智慧树是第三方服务。应用应在用户明确选择复用教务凭据后再创建登录对象。

```swift
@MainActor
func begin(client: WUSTLoginClient, password: String) throws -> ZhihuishuLogin {
    let login = try ZhihuishuLogin(client: client, teachingPassword: password)
    login.onStateChange = { state in
        switch state {
        case .preparing: break
        case .awaitingUser: break  // 展示官方登录表单
        case .signedIn: break      // 智慧树确认会话有效
        case .failed: break        // 页面加载或表单准备失败
        case .cancelled: break
        }
    }
    return login
}
```

Cookie 变化或网页导航完成时，WF 用这个独立会话请求智慧树的登录状态接口。仅当响应的 `rt` 为真时通知 `.signedIn`。网络错误保留网页，可调用 `checkLogin()` 重新检查，或通过 `try await login.isLoggedIn()` 获取即时状态。状态只证明智慧树会话有效，不证明用户在网页中最终选择的账号与教务账号一致。

登录成功后继续持有该对象使用网页会话。退出、换号或放弃时调用 `login.cancel()` 并释放对象。此会话独立于学校 CAS，应用退出学校账号时也应清理它。
