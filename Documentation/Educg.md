# 希冀首页任务

在 SwiftUI 中展示 `EducgLoginView`。用户在官方学生页自行填写学号、密码和验证码。登录成功后 WF 会在独立临时会话里验证学生首页，宿主负责关闭登录界面并保留 client。

```swift
EducgLoginView { result in
    switch result {
    case .success(let client):
        self.client = client
        showingLogin = false
    case .failure(let error):
        message = error.localizedDescription
    }
}
```

```swift
let tasks = try await client.fetchCourseTasks()
let snapshot = client.sessionSnapshot()
```

每次刷新只请求当前会话的 `https://course.educg.net/main.jsp`。不切换课程，不跟随卡片进入作业或考试。保留首页尚未截止的任务，包含尚未开始的任务。首页没有提交状态，不能将这些任务统一标成未提交。空列表只表示首页没有识别到有效任务。

`EducgTask` 提供 id、kind、category（网页类别原文）、title、startTime、deadline。日期按北京时间解析，建议展示时指定 Asia/Shanghai。结果按截止时间、标题自然顺序、id 排列。当前已观察到作业卡片，其他类别仅支持相同布局及起止时间格式。

快照含登录凭据，只能由宿主按账号隔离存入本机 Keychain，不记录或同步。调用 `try await EducgClient.restoreSession(snapshot)` 验证会话。返回 nil 或刷新抛出 `EducgError.loginRequired` 时重新展示登录页。网络或页面异常时保留快照和已有缓存。退出时释放 client 并删除快照。
