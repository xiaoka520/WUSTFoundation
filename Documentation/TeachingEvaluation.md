# 本科教学评价

使用已登录的 `WUSTLoginClient`。学校入口为服务门户 → 教学系统 → 学生评价。

```swift
let batches = try await client.fetchTeachingEvaluationBatches()
// batch 由学生选择，listURL 为空表示页面未提供入口
let courses = try await client.fetchTeachingEvaluationCourses(in: batch)
// course 由学生选择，editURL 为空时不提供编辑
let form = try await client.fetchTeachingEvaluationForm(for: course)
```

- 同一门课可能有不同授课教师，请保留完整的课程对象。分别展示 `isEvaluated`（已评）与 `isSubmitted`（已提交）。
- 通过 `form.criteria` 展示题目、每题上限和已有评分，通过 `commentPrompt`、`comment` 展示意见栏。以每项的 `id` 为键收集学生亲自填写的 `[String: Decimal]`。每项必填，范围为零至该项上限，最多两位小数。
- 根据 `canSave`、`canSubmit` 分别启用操作。暂存调用 `try await client.saveTeachingEvaluationDraft(form, scores: scores, comment: comment)`。**正式提交后不可修改**，学生核对课程、教师、各项评分和意见并确认后，才调用 `try await client.submitTeachingEvaluation(form, scores: scores, comment: comment)`。
- 写入后重新获取课程状态。超时或 `writeUnconfirmed` 表示结果不确定，请刷新列表和问卷核对，避免自动重试。出现 `staleSession` 时需要重新获取课程及问卷。
- 当前读取学校返回的第一页。已用 Safari 的真实批次页、课程页和理论课数值问卷验证解析。其他题型、线上写入和实际成功回执尚未验证。接口不执行网页脚本。
