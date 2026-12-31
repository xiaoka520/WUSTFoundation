# 本科教学评价

```swift
let batches = try await client.fetchTeachingEvaluationBatches()
// batch 由学生选择，listURL 为空表示页面未提供入口
let courses = try await client.fetchTeachingEvaluationCourses(in: batch)
// course 由学生选择，editURL 为空时不提供编辑
let form = try await client.fetchTeachingEvaluationForm(for: course)
```

## 注意事项

仅在用户选定批次和课程后读取表单。缺少入口时不要自行构造链接。
