# 学分完成情况查询

```swift
let progress = try await client.fetchCreditProgress()
for category in progress.courseCategories {
    print(category.name, category.remainingCredits as Any)
}

// 包含要求学分与已获学分均为 0 的课程分类和通选课分类。
let allProgress = try await client.fetchCreditProgress(includeAllGeneralElectives: true, includeAllCourseCategories: true)
```

## 注意事项

默认会隐藏部分零学分类别。需要完整列表时同时启用示例中的两个选项。
