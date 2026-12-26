# 一卡通与宿舍电费

可直接嵌入 `CampusCardNativeLoginView(account: studentID) { client in … }`。如需自定义界面，使用下方同一套 API。

登录面板用原生控件。初次展示、点击图片换一张或提交失败时，重新获取 challenge 并清空验证码。验证码图片与 challenge 一一对应。按一次登录只提交一次，请勿自动重试。

```swift
let challenge = try await CampusCardLogin.challenge()
// 显示 challenge.imageData，待用户填写后再提交
let client = try await challenge.login(account: studentID, password: cardPassword, captcha: code)
let balance = try await client.cardBalance()
let meter = try await client.electricity()
```

两个查询各自处理错误。未绑定房间也能单查卡余额。如果首页余额不可用，可展示电表响应中的 `meter.cardBalance`。电费按 `meter.address` 区分，`quantity` 单位为度，`price` 单位为元/度。优先显示实返 `balance`，缺失时可将 `estimatedBalance` 标为「估算」。缺失与 0 要分开。

客户端仅在内存中使用。电费和卡余额复用同一客户端。退出或切换账号时丢弃客户端及旧结果，取消进行中的请求。仅在 `CampusCardError.loginRequired` 时提示重新登录一校通，不触发学校 CAS。不保存或记录密码、验证码、令牌或请求正文。

## 协议与实现

全部请求通过 URLSession 发往学校一校通 HTTPS 服务。登录时按 PC 端协议获取公钥上下文，以 SM4 解开平台包装，使用 SM2 C1C3C2 加密师生表单，提交 id 和 params。SM2、SM3、SM4 均由 Swift 实现，随机数使用系统 SecRandomCopyBytes。不加载脚本或网页，不执行自动刷新或绑卡。实现限用于一校通互操作，未经过独立安全审计。
