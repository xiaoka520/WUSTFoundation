# 第二课堂成绩单

## App 调用

```swift
let transcript = try await client.fetchSecondClassTranscript()
```

## 注意事项

复用第二课堂会话或学校单点登录会话，无需先校验教务会话。空结果和请求失败应分别处理。
