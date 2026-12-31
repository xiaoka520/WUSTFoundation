# 本科生课程成绩查询

## App 接入步骤

```swift
let options = try await client.fetchGradeQueryOptions()
```

```swift
let report = try await client.fetchGrades(query: GradeQuery(
    termID: selectedTermID,
    courseNatureID: nil,
    courseName: "",
    displayMode: .all,
    includesRetakes: false
))
```

```swift
let report = try await client.fetchGrades()
```

## 返回字段及示例

```swift
for record in report.records {
    let name = record.courseName
    let scoreText = record.score
    let creditText = record.credits
}
```

## 注意事项

使用查询选项返回的标识。成绩可能是等级或文字，保留原始显示值。切换学期后重新查询。
