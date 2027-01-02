# 一卡通验证码

原生 `CampusCardNativeLoginView` 取得验证码后在后台识别并自动填入，保留原图、编辑和刷新功能。模型失败时保留同一挑战供人工输入。填写完成后仍需主动点击登录，不自动提交密码。

服务调用支持不填写验证码的重载：

```swift
let challenge = try await CampusCardLogin.challenge()
let client = try await challenge.login(account: account, password: campusCardPassword)
```

不填写验证码的重载直接识别当前图片，只提交一次一卡通登录请求。已有一卡通会话由宿主优先恢复。本接口不会自行续登或更新 token。原先显式传入 `captcha:` 的方法仍可使用。

仅识别、不提交凭据：

```swift
let code = try await challenge.recognizedCaptcha()
```

请传入原始 120×40 RGB 图片。识别可能出错，保留手动输入和刷新入口。
