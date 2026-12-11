# 校车时刻表

```swift
let schedule = try await client.fetchCampusShuttleSchedule()
```

公开方法与返回模型不变。FiveEggs 需更新 WUSTFoundation revision；已有教务会话不等于已有门户会话。

校车查询优先走[原门户](https://portal.wust.edu.cn/#/index70)。认证、请求或表格解析失败时，再尝试[新门户](https://portaltest.wust.edu.cn/#/xcxq)；取消请求时直接停止。「打开门户原表」仍指向原门户。

两个门户分别使用自身的 `tryLoginUserInfo` 和 `/auth`，只读取适用于请求门户的 Cookie。认证回跳中的 `tokenId` 优先用于读取用户信息。原门户查询卡片使用用户信息的 `accessToken`；新门户优先使用认证回跳中的 `Authorization`，其次使用用户信息、回跳或自身 Cookie 中的 `tokenId`。用户信息、卡片 JSON 和表格解析全部成功才返回时刻表。

- `CampusShuttleError.authenticationRequired`：门户/统一认证仍未登录或要求额外交互。App 提供官方登录提示，不提示“检查网络连接”，也不使已有教务会话失效。
- `unexpectedStatusCode` / `rejected`：HTTP 或业务拒绝；不会无限触发 SSO。
- `invalidResponse`：用户信息/卡片响应结构无法识别。
- `invalidSchedule`：卡片内容不是当前解析器支持的校车表格，不能当空车次返回。
- 网络错误保持原始 URLError。

一次查询中每个门户最多恢复一次。跳转仅允许当前门户和学校认证站点的 HTTPS GET/HEAD。两个门户的请求不会直接传递彼此的凭据；不记录 Cookie、Token、查询参数或响应正文。

已登录的 Safari 可从两个门户读取校车卡片。自动回归覆盖主源成功、主源失败后的切换、各门户的凭据选取及取消。App 内真实账号的自动切换仍需验证。

宿主可通过 `fetchCampusShuttleSchedule(renewSession:)` 提供凭证续期回调。主备门户均要求认证后，WF 调用一次回调并用返回的客户端重试。App 从安全存储选择通行密钥或密码，WF 的现有登录接口处理自动 OTP 和待完成二次验证。回调应强制凭证登录，避免只恢复教务 Cookie。重试失败直接返回错误，不重复调用回调。

校车凭证续期应向 `SchoolLoginDestination.campusShuttle` 提交通行密钥或密码登录，CAS service 为原门户 `/shiro-cas`。WF 沿用自动 OTP 和待完成二次验证流程，保留主备门户各自的 Cookie，并在需要时建立教务会话供账号校验。原门户用户信息未返回 accessToken 时，可使用其已验证的 CAS Cookie 查询卡片。

自动二次验证中止后，读取 `client.automaticReAuthFailure` 获取阶段、错误类型、错误码和可显示的说明。阶段区分学校未提供 OTP、缺少密钥、密钥读取失败、切换方式失败、提交失败、OTP 通过后的会话校验失败，以及自动尝试被拒绝。原始错误继续抛出，待验证 challenge 保持原有生命周期；取消、注销或开始新认证会清除失败信息。信息不包含账号、Cookie、Token、OTP 密钥、验证码或响应正文。

二次验证提交兼容 JSON 和 HTTP 301/302/303 导航响应。导航仅允许指向学校登录页或本次原始 CAS service；随后仍需沿用同一会话完成 CAS 并确认业务落地，重定向本身不代表 OTP 已通过。返回二次验证页、缺少 Location 或其他目标均不会记为认证成功。

校车门户 `/shiro-cas` 回调若返回指向同一门户主页的 HTTP Location，认证和门户 SSO 的跳转代理会先改为 HTTPS 再跟随。此兼容仅适用于已知主备门户、HTTPS 回调来源、只读且无请求体的主页导航；其他 HTTP 跳转仍被拒绝。诊断另记录源与目标 scheme，避免将业务回跳故障误判成验证码提交拒绝。

通行密钥与密码＋OTP共用 WF 的登录完成流程：门户认证（包括二次验证）完成后，在同一个 Cookie 容器中补齐学校身份会话，再执行原有教务会话与学生身份校验。门户签发的会话未必包含可复用的学校 SSO；公共流程通过本次凭证的内存续接操作完成教务 service 登录。续接操作只随待完成认证保留，不写入磁盘，取消、注销或新认证时释放。第二个 service 若要求二次验证，按新 challenge 完成，自动 OTP 次数仍受各 challenge 的原有上限约束。门户 Cookie 保留到最终客户端。已在 iPhone 单独验证仅密码＋OTP的校车续期成功读取 16 条班次，未调用通行密钥。

若同一会话已收到有效教务域 Cookie，完成登录时直接执行教务会话及学生身份校验，不再次交换 CAS ticket，以免覆盖刚建立的会话。已在 iPhone 验证强制校车通行密钥续期、身份校验和 16 条班次读取成功，未回退密码或 OTP。
