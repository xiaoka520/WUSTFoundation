# 超星课程任务与通知

课程考试、合并后的作业和作业通知（含部分结果）分别按截止时间从早到晚返回，无截止时间的排在最后。截止时间相同则按中文标题自然升序排列，数字按数值比较，例如练习 2 排在练习 10 前。两项都相同则保留来源顺序。

## 课程任务

```swift
let tasks = try await sites.read(.chaoxing, using: current, authenticate: authenticateSite) {
    try await $0.fetchChaoxingCourseTasks()
}
let exams = tasks.exams
let assignments = tasks.assignments
let canReplaceTaskCache = tasks.missingLists.isEmpty
```

读取「我学的课」根目录中的在学课程。逐课读取列表，不进入作答页，也不访问收件箱。课程文件夹和归档课程暂不展开。

- 考试取自任务中心考试列表。作业合并旧版作业列表的作业图标和课堂活动中的 AI 实践（类型 77）。通过 `icon` 区分三种来源。签到等其他活动忽略。
- 旧版作业列表需要课程首页下发的临时参数。只在本次请求期间使用。新版任务中心的 `endTime` 可能为零，即使作业已有截止时间。
- `remainingText` 保存旧版倒计时原文。此时 `deadline` 根据响应的 HTTP Date 加上倒计时估算，缺少 Date 时使用本机时间。显示时请标注约数，缓存后不要直接展示旧倒计时。考试和 AI 实践使用服务端毫秒时间戳。未知截止时间保留并排在最后。
- 已识别为完成或过期的项目不返回。展示缓存前再次调用 `isExpired()`。旧版作业按页面提供的 nowPage 和 pageNum 逐页读取，合计行数与进度分母核对。页号重复、后续页请求失败、行数不符或待办行缺少必要字段时，保留已读有效行并标记该列表不完整。课程目录解析失败会抛出 `ChaoxingCourseError`，可区分课程编号、班级编号及课程成员标识异常。通过 `missingLists` 每项的 `reason.localizedDescription` 获取该列表的失败原因。当 `missingLists` 非空时提示对应课程和来源加载不完整，避免将空结果当作全部完成。
- 任务和通知分别缓存。课程入口和参数已在 Safari 核对，Swift 客户端仍需真机端到端验证。

## 作业通知

使用已有学校登录态的 `WUSTLoginClient` 查询个人收件箱。

```swift
let result = try await client.fetchChaoxingAssignmentResult()
let assignments = result.notices
let canReplaceCache = result.incompleteReason == nil
```

真机观察到第二页仍返回 `lastPage=0`，下一页仅返回成功的 `status`。已读到有效通知页并取得游标后，HTTP 200 且只有成功状态字段的响应按正常末页处理。首屏缺少 `notices` 仍报错。后续页若缺少该键但包含其他字段，`incompleteReason` 提供失败页码和原因，即使筛选后没有作业也应提示用户，不能覆盖完整缓存。原数组接口 `fetchChaoxingAssignmentNotices()` 遇到部分结果继续抛错。

- 匹配时忽略首尾空白，只接受 `作业:` 和 `作业：` 两种前缀。返回原标题，已读、未读均可返回。
- 从列表正文提取「结束时间」或「截止时间」，按北京时间解析到分或秒。到达截止时刻即从结果中过滤，不会删除超星原通知。尚未开始的作业保留。缺少时间或格式无法识别时保留，`deadline` 为 nil。
- 返回标题、纯文本正文、可选通知 ID 和截止时间。若应用缓存结果，展示前用 `!notice.isExpired()` 再过滤一次。通知无法证明作业是否已提交。
- 读取列表时按游标翻页，按非空通知 ID 去重。不会请求详情或主动标记已读。未认证时尝试一次[武科大超星 SSO](https://fysso.chaoxing.com/cassso/whkjdx)，遇到学校官方登录表单时，带 `renewSession` 的重载会请求一次 `.chaoxing` 定向续登并重查。普通重载抛出 `ChaoxingInboxError.loginForm`。其他未认证响应抛出 `ChaoxingInboxError.authenticationRequired`。请求失败时不要清空上一次缓存。

列表参数与字段参考[公开客户端的通知查询](https://github.com/DanMo661/xuexitong-cli/blob/main/xuexitong_mcp/client.py)。已核对浏览器收件箱入口。匿名实测默认 IPv4 和允许 IPv6 的客户端均能从收件箱跳转到学校登录表单。真机已读到前两页，服务端未读状态变化待验证。

## 响应诊断

捕获 `ChaoxingInboxError.response(let issue)`。可展示 `issue.page`（从 1 开始）、`issue.httpStatus`、`issue.reason.rawValue` 和 `issue.valueType`。这些字段不含原始内容或游标。不要依赖 Swift 枚举桥接到 NSError 时的数字编号，新增枚举成员可能改变编号。

解析器仅对根对象、`notices` 和 `list` 额外尝试一次 JSON 字符串解码。空数组或明确的末页标志结束翻页。非空且未标记末页时，缺失、无效或重复的游标会抛出对应错误，不会把前几页作为完整结果返回。解析失败不会触发凭据续登。
