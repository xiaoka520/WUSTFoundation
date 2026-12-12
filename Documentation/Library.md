# 图书馆只读接口接入

图书馆查询现在优先复用当前 Client 的统一认证会话。缺少图书馆 Cookie 或业务响应未认证时，库通过官方 CAS 登录入口为精确的 `https://libsys.wust.edu.cn:443/meta-local/opac/cas/rosetta` service 请求票据、跟随正常 HTTPS 重定向，在同一 URLSession 中建立图书馆 Cookie，并用 `/meta-local/opac/users/stats` 验证，之后重试原查询一次。不保存密码、不恢复旧 TGT 接口、不在后台循环保活。

FiveEggs 可先调用 `try await client.ensureLibrarySession()` 获取经验证的 `LibraryStatistics`，也可直接使用下方原有查询 API，它们都按需恢复。

### 按图书馆目标续登

宿主已有授权的登录方式时，可以对只读查询使用 `client.withLibrarySession(renewSession:perform:)`。先执行原查询。仅当 CAS 明确返回登录表单，WF 才调用一次续登回调，传入 `SchoolLoginDestination.library`。宿主将该目标传给现有登录接口，核对学号后返回客户端。WF 用返回的客户端再查一次，失败直接上抛。宿主应合并并发续登，并在连续失败时停止自动尝试。

与校车相同，认证先以目标服务为入口。图书馆使用保留 `:443` 的 `LibraryAuthentication.serviceURL`，如需教务身份校验则沿用同一认证流程补齐教务会话。只有读者业务接口成功才算查询成功。未传入续登回调的原查询行为不变。

低层请求仍可能抛出 `LibraryError.authenticationRequired`。自动单点登录失败时，请匹配 `LibraryError.ssoFailed(let reason)`，并更新原有穷举分支。错误只描述当前响应，不能据此推断密码错误或学校账号已过期。

| LibrarySSOFailure | 观察到的结果 |
| --- | --- |
| `.loginForm` | 统一认证返回登录表单 |
| `.secondaryVerification` / `.gatewayVerification` | 需要二次验证或网关验证 |
| `.unrecognizedPage` | 未识别的认证页 |
| `.httpStatus(Int)` | 认证过程返回非 200 状态，重定向另行处理 |
| `.missingLibrarySession` | 已到达图书馆，缺少适用于统计接口的会话 |
| `.statisticsRejected` | 统计接口拒绝新会话 |
| `.queryRejected` | 统计已成功，后续查询仍要求认证 |

明确冻结时抛出 `AuthServerCredentialError.accountFrozen`，应停止自动认证。未注册服务和未完成的重定向分别为 `LibraryError.casServiceNotRegistered` 和 `.unexpectedRedirect`。只有需要交互时才引导用户通过官方 `LibraryAuthentication.loginURL` 验证。库不重放密码，不附带响应正文、票据或账号信息。

匿名实测：图书馆首页返回 HTTP 403；完整 CAS 回调入口跳转认证中心，学校生成的 service 保留 `:443`。直接访问 CAS 时，精确 service 返回登录表单；省略 `:443` 或用首页作 service 返回“应用未注册”（HTTP 200）；统计接口匿名返回 401。因此首页 403 与错误 service 是两种不同现象，不能仅凭旧 403 判定是 CAS 拒绝。成功判定只使用统计业务响应，并要求合法的非负 `loanCount`，不以 HTML 200 或仅收到 Cookie 为准。

已覆盖合成 SSO、会话失效恢复一次、交互登录、统计拒绝及服务未注册；实际已登录账号静默换票和真实借阅数据尚未验收。所有跳转只接受 auth/libsys/atrust 的 HTTPS GET/HEAD，不记录票据、Cookie 值或 URL 查询参数。

| 卡片 | 统计字段 | 明细方法 |
| --- | --- | --- |
| 当前借阅 | `loanCount` | `fetchLibraryCurrentLoans(page:pageSize:)` |
| 即将到期 | `expireCount` | `fetchLibraryOverdueSoon(page:pageSize:)` |
| 滞纳金｜违章 | `fineSum` | `fetchLibraryFines(page:pageSize:)` |
| 我的请求 | `requestCount` | `fetchLibraryRequests(page:pageSize:)` |
| 我的书单 | `booklistCount` | `fetchLibraryBooklists()` |

`fineSum` 以 `Decimal?` 暴露服务端金额。滞纳金明细的条数取 `totalItems`，它对应服务端的 `data.total`。其余四个统计字段用 `Int?`，缺失字段为 `nil`。统计的其他字段仍可从 `statistics.fields` 读取。

```swift
let stats = try await client.fetchLibraryStatistics()
let requests = try await client.fetchLibraryRequests()
let fines = try await client.fetchLibraryFines()
let booklists = try await client.fetchLibraryBooklists()
if let id = booklists.first?.id {
    let books = try await client.fetchLibraryBooklistBooks(id: id)
}
```

`LibraryPage` 保留响应给出的页号、每页条数、总条数与总页数。例如请求每页 5 条但响应给出 10 条时，`pageSize` 为 10。已有的 `fetchLibraryDashboard()` 继续一次返回统计、当前借阅和即将到期分页。

请求、滞纳金和书目条目目前使用 `LibraryRecord`，也就是保留字段名和值的 JSON 对象。采集样本中这几种条目都是空数组。书单对象另外提供模板中出现的 ID、名称、封面、描述、点击数和书目数。

| 方法和路径（相对 `/meta-local/opac`） | 参数 |
| --- | --- |
| GET `/users/stats` | 无 |
| GET `/users/loans`、`/users/overdue_soon` | `page`、`pageSize` |
| GET `/users/fines` | `page`、`pageSize` |
| GET `/users/requests/list` | `requestFlagStatus=all`、`processStatus=0`、`page`、`pageSize` |
| GET `/booklists/tree` | 无 |
| GET `/booklists/{id}/info` | 书单 ID，入口为 `fetchLibraryBooklistInfo(id:)` |
| POST `/booklists/{id}/detls` | 书单 ID 和 JSON 分页参数 `page`、`pageSize`，用于只读书目查询 |

调用方已有图书馆 Cookie 时，也可用 `LibraryService` 的对应方法，传入 Cookie 与 URLSession。业务响应中的非成功码抛 `LibraryError.serviceRejected`。图书馆数据请求的 HTTP 302 按所采集的登录跳转处理。

Demo 登录后选主菜单 **12**，进入五项查询。请求、滞纳金及书目页面显示总条数和条目字段名。本次按用户提供的抓包结果实现。书单详情的成功响应格式仍待非空书单确认。新增代码尚未编译或运行测试。
