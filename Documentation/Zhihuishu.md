# 智慧树学校单点登录

应用取得当前学号的本机授权后，通过已登录的学校客户端建立智慧树会话。

```swift
let session = try await school.prepareZhihuishuSession()
let snapshot = try await session.sessionSnapshot()
let tasks = try await session.fetchCourseTasks()
```

学校要求重新认证时，由调用方决定是否允许校园续期。已有学校绑定的应用可以使用 `prepareZhihuishuSession(binding:applicationName:authenticate:)` 处理本次 CAS 表单。需要额外验证时停止自动登录。旧版独立密码、验证码及网页登录 API 已移除。

学校会话只参与 CAS。平台会话校验回调、学校、学号和最终登录状态，凭证与回调地址不得记录。调用 `await session.logout()` 只清理该平台的本机会话。

旧快照格式保持兼容。使用 `try await WUSTLoginClient.restoreZhihuishuSession(snapshot, studentID: currentStudentID)` 校验学号并在线确认状态。返回 nil 表示快照不可用。网络失败会抛错，应保留快照。仅在安全存储中保存快照，授权按设备、学号及平台分别记录。

[课程待办](ZhihuishuCourseTasks.md)
