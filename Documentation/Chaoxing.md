# 超星课程任务与通知

## 课程任务

```swift
let tasks = try await sites.read(.chaoxing, using: current, authenticate: authenticateSite) {
    try await $0.fetchChaoxingCourseTasks()
}
let exams = tasks.exams
let assignments = tasks.assignments
let canReplaceTaskCache = tasks.missingLists.isEmpty
```

## 作业通知

```swift
let result = try await client.fetchChaoxingAssignmentResult()
let assignments = result.notices
let canReplaceCache = result.incompleteReason == nil
```

## 注意事项

复用同一账号的站点会话。任务按截止时间排序。只取得部分结果时要提示用户，保留未成功查询的课程数据。
