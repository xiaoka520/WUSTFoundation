# 本科生培养方案

## App 调用

```swift
let plan = try await client.fetchTrainingPlan()
```

```swift
let plan = try await TrainingPlanService().fetchTrainingPlan(
    cookie: cookie,
    using: session
)
```

## 显示与深色模式

```swift
if let cell = table.cell(atRow: 2, column: 0) {
    print(cell.text)
}
```

## 注意事项

合并单元格按行列位置读取。保留原始表格内容，缺失的学分不要补为零。
