# 站点会话恢复

每个已登录账号创建一个 `SchoolSiteSessions(username:)`。退出或切换账号时调用 `close()`。管理器在主 actor 保存站点客户端，网络读操作由 `WUSTLoginClient` 执行。密码、通行密钥的选择、账号校验、交互式二次验证和持久化由宿主负责。

```swift
let notices = try await sites.read(.chaoxing, using: schoolClient, authenticate: authenticateSite) {
    try await $0.fetchChaoxingAssignmentNotices()
}
```

传入普通只读方法，避免再嵌套带续登回调的重载。站点服务先尝试自己的 Cookie 和 CAS。下表中的错误才会触发宿主认证，成功后重读一次。二次读取的错误直接上抛。

| 站点 | 允许续登的条件 |
| --- | --- |
| 图书馆、第二课堂、超星 | 各自明确识别学校 CAS 登录表单 |
| 校车 | 主备门户均要求认证 |
| 个人中心 | 资料或头像服务确认需要认证 |

同一站点的并发请求共享续登任务。不同站点串行使用凭据，各自保存客户端。每个管理器每站最多一次自动凭据尝试，已验证的手动登录可通过 `install(_:for:)` 更新客户端。账号检查比较客户端用户名，宿主仍需校验真实登录身份。教务主会话单独管理。

身份码使用 `fetchIdentityQRCode(renewSession:)` 配合 `sites.renew`，只重试签发前的准备查询。禁止用通用读取接口包装签发、支付等有副作用的请求。
