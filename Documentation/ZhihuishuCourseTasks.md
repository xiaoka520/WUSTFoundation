# 智慧树课程待办

在已登录或成功恢复会话的 `ZhihuishuClient` 上调用。任务读取仅使用原生 HTTP。只查询共享课和翻转课的课程目录、作业列表与考试列表，不依赖重要提醒，不打开试题。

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
- `startsAt`、`deadline` 为绝对时间，接口未标时区的时间按北京时间解析。`durationMinutes` 表示考试时长。展示缓存时用 `isExpired(at:)` 再次过滤。允许迟交且仍可作答的翻转课作业会保留，按 `allowsLateSubmission` 区分。
- 任务 ID 包含课程类别、课程、批次、任务类别和记录标识。缓存仍需按学号隔离。换号、退出时取消读取并清除对应缓存。
- `missingLists` 区分目录和各课程下的作业或考试。分页失败或结果结构异常时标记该列表缺失，保留其他成功列表。`issues` 中的每一项包含缺失来源 `list` 和具体原因 `reason`。两个目录均无法取得且无有效课程时抛出 `ZhihuishuCourseError.directoriesFailed(shared:flipped:)`，分别保留两种原因。会话检查失败直接抛错。

WF 复用已验证的智慧树会话，直接查询两类目录及各自的作业、考试接口。最多并行读取两门课。接口失败不加载网页或执行页面脚本。登录验证码组件仍使用 WebKit。

macOS Demo 使用 `swift run WUSTDemo --zhihuishu-tasks`，登录后仅输出每类课程和待办数量及缺失来源。普通 `--zhihuishu-login` 不查询课程。

## 排查部分结果

检查 `result.issues` 的列表类别与错误原因。目录读取失败时，该类别下的课程不会发起任务请求。单个列表失败不影响同一课程的另一列表。取消或账号校验失败会中止整次读取。

翻转课列表在业务成功、`rt.list` 为空数组且 `rt.rowCount` 明确为 null 时按零条处理。缺少列表、缺少计数或非空数组配空计数仍按异常处理。

共享课作业或考试接口若要求单点登录，客户端只接受指向本次列表的智慧树 passport 服务，使用同一会话通过 GET 完成票据回调。回调必须返回原接口，随后仅重发一次只读列表请求。目录和翻转课不跟随跳转。
