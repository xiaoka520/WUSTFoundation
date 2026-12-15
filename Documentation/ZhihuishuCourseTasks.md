# 智慧树课程待办

在已登录或成功恢复会话的 `ZhihuishuClient` 上调用。需要 WebKit，建议前台刷新。只查询共享课和翻转课的课程目录、作业列表与考试列表，不依赖重要提醒，不打开试题。

```swift
let result = try await client.fetchCourseTasks()
let assignments = result.assignments
let exams = result.exams
if !result.isComplete {
    // 提示用户并保留上次完整缓存。通过 result.missingLists 定位缺失来源。
}
```

- `courses` 包含本次读到的课程，即使该课程没有待办。共享课以开课批次区分，翻转课以课程 ID 区分。同名课程分别保留。
- `assignments` 包括共享课未提交的章节测试和翻转课待做、需重做的作业。`exams` 包括尚未开始的考试。两组分别按截止时间、标题自然升序排序，未知截止时间在最后。
- `startsAt`、`deadline` 为绝对时间，网页未标时区的时间按北京时间解析。`durationMinutes` 表示考试时长。展示缓存时用 `isExpired(at:)` 再次过滤。允许迟交且仍可作答的翻转课作业会保留，按 `allowsLateSubmission` 区分。
- 任务 ID 包含课程类别、课程、批次、任务类别和记录标识。缓存仍需按学号隔离。换号、退出时取消读取并清除对应缓存。
- `missingLists` 区分目录和各课程下的作业或考试。分页失败、结果结构异常、无法打开课程列表时尽量保留已读记录。`issues` 中的每一项包含缺失来源 `list` 和具体原因 `reason`。两个目录均无法取得且无有效课程时抛出 `ZhihuishuCourseError.directoriesFailed(shared:flipped:)`，分别保留两种原因。会话检查失败直接抛错。

WF 为本次读取创建独立的临时 WebKit 存储，使用客户端已验证的智慧树会话。由官网页面构造请求，读取六个指定列表的必要字段。共享课通过课程卡片的「作业考试」入口定位未提交列表。翻转课分别打开作业、考试标签。网页改版、网络中断或加载超时可能产生部分结果。

macOS Demo 使用 `swift run WUSTDemo --zhihuishu-tasks`，登录后仅输出每类课程和待办数量及缺失来源。普通 `--zhihuishu-login` 不查询课程。

## 排查部分结果

在设备控制台筛选子系统 `WUSTFoundation`、类别 `ZhihuishuCourses`。失败记录只包含列表类别、阶段、页序、错误分类和共享课登录跳转次数。共享课的 `sharedMenu` 表示定位课程菜单，`sharedDestination` 表示等待官网生成列表地址，`pendingTab` 表示等待共享课默认未提交列表。作业和考试共享一次等待，只有一个列表返回时仍保留该列表。若检测到已提交标签被选中则停止读取。翻转课的 `examTab` 表示切换考试标签。后续阶段包括 `response`、`decode`、`row` 和 `pagination`。不要附上完整网页、链接参数或会话数据。

翻转课列表在业务成功、`rt.list` 为空数组且 `rt.rowCount` 明确为 null 时按零条处理。缺少列表、缺少计数或非空数组配空计数仍按异常处理。
