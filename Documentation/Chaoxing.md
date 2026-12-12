# 超星作业通知

使用已有学校登录态的 `WUSTLoginClient` 查询个人收件箱。

```swift
let assignments = try await client.fetchChaoxingAssignmentNotices()
```

- 仅保留去掉首尾空白后以全角 `作业：` 开头的标题。已读、未读均可返回。
- 从列表正文提取「结束时间」或「截止时间」，按北京时间解析到分或秒。到达截止时刻即从结果中过滤，不会删除超星原通知。尚未开始的作业保留。缺少时间或格式无法识别时保留，`deadline` 为 nil。
- 返回标题、纯文本正文、可选通知 ID 和截止时间。若应用缓存结果，展示前用 `!notice.isExpired()` 再过滤一次。通知无法证明作业是否已提交。
- 读取列表时按游标翻页，按非空通知 ID 去重。不会请求详情或主动标记已读。未认证时尝试一次[武科大超星 SSO](https://fysso.chaoxing.com/cassso/whkjdx)，遇到学校官方登录表单时，带 `renewSession` 的重载会请求一次 `.chaoxing` 定向续登并重查。普通重载抛出 `ChaoxingInboxError.loginForm`。其他未认证响应抛出 `ChaoxingInboxError.authenticationRequired`。请求失败时不要清空上一次缓存。

列表参数与字段参考[公开客户端的通知查询](https://github.com/DanMo661/xuexitong-cli/blob/main/xuexitong_mcp/client.py)。已核对浏览器收件箱入口。匿名实测默认 IPv4 和允许 IPv6 的客户端均能从收件箱跳转到学校登录表单。Swift 全新登录、真实列表结构及服务端未读状态变化待验证。

## 响应诊断

捕获 `ChaoxingInboxError.response(let issue)`。可展示 `issue.page`（从 1 开始）、`issue.httpStatus`、`issue.reason.rawValue` 和 `issue.valueType`。这些字段不含原始内容或游标。不要依赖 Swift 枚举桥接到 NSError 时的数字编号，新增枚举成员可能改变编号。

解析器仅对根对象、`notices` 和 `list` 额外尝试一次 JSON 字符串解码。空数组或明确的末页标志结束翻页。非空且未标记末页时，缺失、无效或重复的游标会抛出对应错误，不会把前几页作为完整结果返回。解析失败不会触发凭据续登。
