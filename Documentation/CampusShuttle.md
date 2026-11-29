# 校车时刻表

```swift
let schedule = try await client.fetchCampusShuttleSchedule()
```

公开方法与返回模型不变。FiveEggs 需更新 WUSTFoundation revision；已有教务会话不等于已有门户会话。

查询先尝试门户 `tryLoginUserInfo`。未认证时，复用同一个 URLSession GET 门户 `/auth`，service 为官方校车页面 `https://portal.wust.edu.cn/#/index70`，跟随学校 HTTPS CAS 重定向，再重读一次。正常门户脚本读取 `tokenId` Cookie 作为初始化 Authorization；库按相同方式处理，并用用户信息响应的 accessToken 请求校车卡片。入口页面 200 不算成功，须用户信息、卡片 JSON 和表格解析全部通过。

- `CampusShuttleError.authenticationRequired`：门户/统一认证仍未登录或要求额外交互。App 提供官方登录提示，不提示“检查网络连接”，也不使已有教务会话失效。
- `unexpectedStatusCode` / `rejected`：HTTP 或业务拒绝；不会无限触发 SSO。
- `invalidResponse`：用户信息/卡片响应结构无法识别。
- `invalidSchedule`：卡片内容不是当前解析器支持的校车表格，不能当空车次返回。
- 网络错误保持原始 URLError。

每次查询最多恢复一次；后续可复用门户 Cookie。仅允许 portal/auth/atrust 的 HTTPS GET/HEAD 跳转，不提交密码或重放旧票据，不记录 Cookie、Token、查询参数或响应正文。

核对证据：匿名请求官方 `/auth?service=…` 跳转到统一认证 `/lyuapServer/login`，继而 `/authserver/login`；当前门户公开脚本 `assets/js/app.07b.js` 使用此入口及 tokenId/tryLoginUserInfo，卡片接口仍为 queryAppointCard。以上不代表已认证用户链路或当前实际车次已验收。缺少有效门户账号会话，最新时刻表 HTML 尚未获取；合成回归仅覆盖恢复、Cookie 使用、错误区分和表格解析。真实校园会话仍需验证。
