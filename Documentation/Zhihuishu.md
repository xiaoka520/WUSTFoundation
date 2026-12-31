# 智慧树学校单点登录

```swift
let session = try await school.prepareZhihuishuSession()
let snapshot = try await session.sessionSnapshot()
let tasks = try await session.fetchCourseTasks()
```

## 注意事项

先取得当前账号的本机授权，再复用学校客户端建立会话。切换账号后重新获取对应会话。
