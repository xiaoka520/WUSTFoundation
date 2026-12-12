# 智慧树学号登录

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

应用持有登录对象，并将 `login.webView` 嵌入界面。用户阅读协议、点击登录并在同一个网页内完成智慧树要求的滑动或其他验证。WF 不勾选协议，不合成拖动轨迹，不将学校 Cookie 发送给智慧树。教务密码由应用传入，WF 不保存密码到磁盘。若智慧树使用独立密码，可在网页内更正。

Cookie 变化或网页导航完成时，WF 用这个独立会话请求智慧树的登录状态接口。仅当响应的 `rt` 为真时通知 `.signedIn`。网络错误保留网页，可调用 `checkLogin()` 重新检查，或通过 `try await login.isLoggedIn()` 获取即时状态。状态只证明智慧树会话有效，不证明用户在网页中最终选择的账号与教务账号一致。

登录成功后继续持有该对象使用网页会话。退出、换号或放弃时调用 `login.cancel()` 并释放对象。此会话独立于学校 CAS，应用退出学校账号时也应清理它。

## macOS Demo

- `swift run WUSTDemo --zhihuishu-preview` 用占位值检查选校、填表及匿名状态，不加载本地登录文件，不提交。
- `swift run WUSTDemo --zhihuishu-login` 复用 Demo 的教务凭据并展示官网。追加 `--prompt-password` 可临时输入其他密码。成功后 Demo 关闭窗口并清理临时会话。
