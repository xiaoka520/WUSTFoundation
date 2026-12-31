# 希冀首页任务

## 原生独立账号登录

```swift
EducgNativeLoginView(snapshot: savedSnapshot) { client in
    self.client = client
    showingLogin = false
}
```

## 希冀专用 CNN 验证码识别

```swift
let challenge = try await EducgLogin.prepare(account: account)
let result = try await Task.detached(priority: .userInitiated) {
    try EducgCaptchaRecognizer().recognize(imageData: challenge.captchaImage)
}.value
// 结果仅为预测。用户确认后，使用同一个 challenge 提交 result.code。
```

## 官方网页登录备选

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

## 首页任务与恢复

```swift
let tasks = try await client.fetchCourseTasks()
let snapshot = client.sessionSnapshot()
```

## 注意事项

账号独立登录。验证码与本次挑战配套使用，识别失败时允许手填。按账号安全保存会话快照，退出时清除。
