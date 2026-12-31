# 昵称与身份二维码

```swift
let nickname = try await client.fetchStudentNickname() // String?，未设置/空昵称返回 nil
let qr = try await client.fetchIdentityQRCode()
// qr.imageData：学校原始二维码图片 Data
// qr.sceneID / qr.sceneName：本次通行场景
// qr.fetchedAt / qr.expiresAt：收到图片的时间、保守计算的过期时间
```

## 注意事项

昵称可能为空。身份码按返回场景和过期时间使用，过期后重新获取，不写入日志。
