# 本科生考试安排查询

## App 调用流程

```swift
let options = try await client.fetchExamQueryOptions()
```

```swift
let query = ExamQuery(termID: selectedTermID, categoryID: selectedCategoryID)
let schedule = try await client.fetchExamSchedule(query: query)
```

## 注意事项

从查询选项中选择学期，按学校当地时间处理考试。时间缺失时不要生成提醒，查询失败时不要清空已有安排。
