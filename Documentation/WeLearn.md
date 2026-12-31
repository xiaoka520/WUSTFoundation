# WE Learn 随行课堂原生登录

## 账号密码登录

```swift
let client = try WeLearnClient(account: account)
let step = try await client.login(password: password)
```

## Apple 授权（实验性）

```swift
WeLearnAppleLoginView { result in
    switch result {
    case .success(let client): onSignedIn(client)
    case .failure(let error): onFailure(error)
    }
}
```

## 注意事项

登录成功后调用 `try await client.fetchCourseTasks()` 读取未完成任务。按账号隔离缓存，查询失败时保留上次成功结果。
