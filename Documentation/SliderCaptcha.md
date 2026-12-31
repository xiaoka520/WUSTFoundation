# 新版统一认证与自动滑块

## App 调用

```swift
let result = try await client.loginWithAuthServer(password: password)
if case .authenticated = result {
    let info = try await client.fetchStudentInfo()
}
```

## 单独使用滑块模块

```swift
let session = URLSession(configuration: .ephemeral)
defer { session.finishTasksAndInvalidate() }
let service = AuthServerCaptchaService()
try await service.beginSession(using: session)
let solution = try await service.solveAndVerify(using: session)
// 当前 session 已经通过本次滑块校验；后续登录提交继续使用它。
```

## 注意事项

滑块通过后仍需检查登录结果。手动验证与密码提交必须使用同一客户端。完整登录流程见 [登录](Login.md)。
