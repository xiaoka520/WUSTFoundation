# WE Learn 随行课堂原生登录

## 账号密码登录

使用外教社注册邮箱或手机号和独立密码。调用方应让用户明确输入外教社凭据，不能默认提交学校密码。整个流程只用独立的临时 URLSession，不打开浏览器或 WebView，不读取 Safari 会话。

```swift
let client = try WeLearnClient(account: account)
let step = try await client.login(password: password)
```

在一次登录中保留同一个 client，按每次返回的步骤继续。

| 步骤 | 调用方操作 |
| --- | --- |
| `.imageRequired` | 调用 `try await client.loadCaptcha()` 获取并展示原图。用户手动输入四位图形码后调用 `try await client.login(password: password, imageCode: code)`。刷新图片会替换之前的签名。 |
| `.smsRequired` | 等用户点击获取验证码后调用 `try await client.sendSMS()`。提交时调用 `try await client.verifySMS(code: code)`。 |
| `.authenticated` | 保留 client。可用 `try await client.isLoggedIn()` 查询当前登录状态。 |

`try await client.clearSession()` 清除本地会话和验证状态，切换账号时创建新的 client。不要记录密码、编码后的表单、验证令牌或授权 URL。

## Apple 授权（实验性）

仅在用户明确选择后呈现 `WeLearnAppleLoginView`，由宿主提供关闭按钮，结束后移除视图。重试需要创建新视图。

```swift
WeLearnAppleLoginView { result in
    switch result {
    case .success(let client): onSignedIn(client)
    case .failure(let error): onFailure(error)
    }
}
```

该路径使用临时 WKWebView 加载外教社的 Apple 授权入口，不启动外部浏览器。Apple 授权结果由外教社处理。WF 只接收回到 WE Learn 的授权回调，校验 state 后在原生会话中完成登录检查。不会导入 Apple Cookie 或读取网页表单。Apple 登录成功后 `client.account` 为空，不能用它标识用户或将其与已有学校账号自动关联。

## 会话有效期

两种方式都使用独立的内存会话。登录成功后可调用 `let snapshot = try await client.sessionSnapshot()`，由宿主将 `WeLearnSessionSnapshot` 编码后按本机用户隔离存入 Keychain。快照含登录凭据，不应记录或同步。WF 不保存密码，也不负责落盘。

下次打开时调用 `try await WeLearnClient.restoreSession(snapshot)`。WF 在新的临时会话中验证登录，成功时返回 client，Cookie 失效或服务端明确要求登录时返回 nil。网络或响应异常会抛错，应保留快照供重试。恢复或请求成功后可再次导出更新后的 Cookie。退出时宿主应同时删除快照并清理内存会话。

登录前观察到的 Apple 授权关联 Cookie 约 15 分钟，不能用于推算登录后的有效期。2026-12-14 的 macOS Apple 登录实测中，`.AspNet.Cookies` 和 `ASP.NET_SessionId` 均未设置客户端到期时间。只有 `area` 显示约 7 天，不能据此推断认证期限。服务端会话超时及续期规则仍未知。

## 联调情况

已确认未登录时的预登录跳转、授权参数及登录状态检查。登录表单、图形码与短信分支按外教社公开登录页实现。macOS 临时宿主已通过真实 Apple 授权、WE Learn 回调及 loginconfirm.aspx 登录状态检查。账号密码登录和 iOS Apple 授权仍待实测。未知回调或无法确认登录时会抛错，不回退到网页。

## 只读查询未完成任务

两种登录方式均可在成功后调用 `let tasks = try await client.pendingTasks()`。返回值只包含官网标记为“未完成”的任务，按北京时间截止日期升序排列，没有可解析截止时间的排在最后。任务的 `id` 由课程 ID 和任务 ID 组成。调用方应按账号隔离缓存。

查询先读取课程角标，仅对有待办的课程读取班级参数和分页任务列表。未完成状态由任务列表提供，独立于课程学习进度和截止日期。查询不进入任务、不修改学习记录、不调度通知。查询失败时应保留上次成功结果，避免误清待办。

已核对 Safari 实际页面和任务参数，筛选逻辑使用模拟数据验证。尚未在原生登录会话中完成接口联调。
