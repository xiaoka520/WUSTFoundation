# 智慧树课程待办

```swift
let result = try await client.fetchCourseTasks()
let assignments = result.assignments
let exams = result.exams
if !result.isComplete {
    // 提示用户并保留上次完整缓存。通过 result.missingLists 定位缺失来源。
}
```

## 注意事项

使用已登录或已恢复的 `ZhihuishuSchoolSession`。部分课程失败时保留已返回的数据并提示结果不完整。
