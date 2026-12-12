# 超星作业通知

使用已有学校登录态的 `WUSTLoginClient` 查询个人收件箱。

```swift
let assignments = try await client.fetchChaoxingAssignmentNotices()
```

- 仅保留去掉首尾空白后以全角 `作业：` 开头的标题。已读、未读均可返回。
- 从列表正文提取「结束时间」或「截止时间」，按北京时间解析到分或秒。到达截止时刻即从结果中过滤，不会删除超星原通知。尚未开始的作业保留。缺少时间或格式无法识别时保留，`deadline` 为 nil。
- 返回标题、纯文本正文、可选通知 ID 和截止时间。若应用缓存结果，展示前用 `!notice.isExpired()` 再过滤一次。通知无法证明作业是否已提交。
- 读取列表时按游标翻页，按非空通知 ID 去重。不会请求详情或主动标记已读。未认证时尝试一次[武科大超星 SSO](https://fysso.chaoxing.com/cassso/whkjdx)，仍未登录则抛出 `ChaoxingInboxError.authenticationRequired`。请求失败时不要清空上一次缓存。

列表参数与字段参考[公开客户端的通知查询](https://github.com/DanMo661/xuexitong-cli/blob/main/xuexitong_mcp/client.py)。已核对未登录重定向及浏览器收件箱入口。Swift 全新登录、真实列表结构及服务端未读状态变化待验证。
