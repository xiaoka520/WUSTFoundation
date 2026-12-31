# 站点会话恢复

```swift
let notices = try await sites.read(.chaoxing, using: schoolClient, authenticate: authenticateSite) {
    try await $0.fetchChaoxingAssignmentNotices()
}
```

## 注意事项

每个账号创建一个 `SchoolSiteSessions(username:)`。退出或切换账号时调用 `close()`。不要在读取闭包中重复提交登录凭据。
