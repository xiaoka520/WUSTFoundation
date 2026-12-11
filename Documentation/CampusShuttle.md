# 校车时刻表

```swift
let schedule = try await client.fetchCampusShuttleSchedule()
```

公开方法与返回模型不变。FiveEggs 需更新 WUSTFoundation revision；已有教务会话不等于已有门户会话。

查询先尝试新门户 `tryLoginUserInfo`。未认证时，复用同一个 URLSession GET 门户 `/auth`，service 为官方校车页面 `https://portaltest.wust.edu.cn/#/xcxq`，跟随学校 HTTPS CAS 重定向，再重读一次。初始化使用 `tokenId` Cookie；查询校车卡片使用用户信息返回的 `tokenId`，缺失时回退到同一会话的门户凭据。入口页面 200 不算成功，须用户信息、卡片 JSON 和表格解析全部通过。

- `CampusShuttleError.authenticationRequired`：门户/统一认证仍未登录或要求额外交互。App 提供官方登录提示，不提示“检查网络连接”，也不使已有教务会话失效。
- `unexpectedStatusCode` / `rejected`：HTTP 或业务拒绝；不会无限触发 SSO。
- `invalidResponse`：用户信息/卡片响应结构无法识别。
- `invalidSchedule`：卡片内容不是当前解析器支持的校车表格，不能当空车次返回。
- 网络错误保持原始 URLError。

每次查询最多恢复一次；后续可复用门户 Cookie。仅允许 portal/auth/atrust 的 HTTPS GET/HEAD 跳转，不提交密码或重放旧票据，不记录 Cookie、Token、查询参数或响应正文。

核对证据：新门户的官方 `/auth?service=…` 直接跳转统一认证 `/authserver/login`；已登录的 Safari 向新门户请求同一校车卡片得到 HTTP 200 并显示班次，公开前端脚本使用 `tokenId` 而非旧门户的 `accessToken`。合成回归覆盖恢复、凭据选取、错误区分和表格解析。库的真实校园会话仍需验证。
