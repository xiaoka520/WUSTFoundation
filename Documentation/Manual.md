# WUSTFoundation 接入指南

在 Xcode 中添加 Swift Package 依赖，将 WUSTFoundation 链接到应用目标。平台与工具链要求见 [README](../README.md)。

## 登录与查询

在异步上下文中调用。以下示例使用用户输入的账号和密码。已有有效会话时直接复用客户端。

```swift
import WUSTFoundation

let client = try WUSTLoginClient(username: account)
switch try await client.login(password: password) {
case .authenticated(let result):
    // 先确认教务会话可用，再查询课表。
    if case .authenticated = result {
        let terms = try await client.fetchAcademicTerms()
    }
case .codeRequired(let challenge):
    let methods = challenge.methods
    // 展示可选方式，保留当前 client 和 challenge。
}
```

二次验证与会话恢复见 [登录](Login.md)，查询失败时参考 [分页与错误处理](QueryUsage.md)。

## 学生基本信息

```swift
let student = try await client.fetchStudentInfo()
let imageData = try await client.fetchStudentAvatar()
let studentWithAvatar = try await client.fetchStudentInfo(includeAvatar: true)
```

按需选择单独读取头像或随资料一起读取。头像可能为空。不要将个人资料、凭据或会话内容写入日志。
