# 昵称与身份二维码

```swift
let nickname = try await client.fetchStudentNickname() // String?，未设置/空昵称返回 nil
let qr = try await client.fetchIdentityQRCode()
// qr.imageData：学校原始二维码图片 Data
// qr.sceneID / qr.sceneName：本次通行场景
// qr.fetchedAt / qr.expiresAt：收到图片的时间、保守计算的过期时间
```

默认使用学校配置的第一个场景；可通过 `fetchIdentityQRCode(sceneID:)` 指定上次返回的场景。未知场景抛 `PersonalCenterError.invalidScene`。低层 API 为 `PersonalCenterService.fetchNickname(using:)` 与 `fetchIdentityQRCode(sceneID:using:)`，接收已有统一认证会话的 URLSession。

昵称来自移动个人中心 `/personalInfo/personalInfo/mobile/queryPersonalInfo` 的 `data.nickName`。库先访问个人中心建立正常会话，按官网的方式附带 `REFERERCE_TOKEN` Cookie 对应的 `refererToken` 请求头。二维码使用该响应提供的官方 H5 地址，仅接受认证域已知身份码路径，从页面静态场景配置取得 sceneWid，再 POST `/authserver/identityQrCode/getExIdentityQrCodePhoto.htl`。返回图片及服务器本次 `validTime`，不执行网页脚本，不读取门禁使用记录，也不修改昵称。

## 刷新实测

2026-11-30，在用户已登录的 Safari 官方身份码页面连续观测约 313 秒。该账号“通行”接口 HTTP 200，`errcode="0"`，`validTime=15`（单位秒），图片为 data:image Base64。末段请求时点为 204、220、235、250、265、280、295、310 秒；图片更新后剩余有效期均约 15 秒。网页时钟每秒更新，到接口返回的过期时刻自动重新请求；“时钟更新”不等于“二维码每秒刷新”。不同场景/服务器配置可以改变 validTime，因此库不把 15 秒写死。

`expiresAt` 用请求开始时间加服务器有效秒数计算，扣除了请求耗时，避免把网络延迟算成额外有效期；如果收到时已过期则报错。App 仅在身份码可见时获取/刷新，按 `expiresAt` 安排下一次获取，离开页面后取消定时任务，回到页面重新获取。包不后台保活或无限重试。

身份码是短期身份凭证，不应持久化、写日志、提交仓库或显示过期缓存。模型未实现 Codable，description/debugDescription 不输出图片内容。昵称缺失与认证过期区分：`authenticationRequired` 要求用户完成官方认证，`unavailable` 表示没有可用场景/入口，`rejected` 是业务拒绝，`invalidImage` / `invalidResponse` 是返回异常。

已在真实浏览器会话核对昵称接口、二维码接口及刷新周期。原生 SDK 的请求编排、解析、TTL 和 Client 接入使用合成数据回归；尚未用真实账号单独验收原生 SDK 完整链路。没有保存真实二维码、Cookie、场景标识或用户资料样本。

需要同时显示昵称和头像时可调用 `try await client.fetchStudentDisplayProfile()`。它校验个人中心返回的学号，复用同一会话中身份码准备阶段读取的个人资料，不额外访问 `queryUserData`。头像缺失或无法解码时返回 nil。个人资料在 30 秒内最多供两个不同用途各读取一次，身份码仍独立签发。
