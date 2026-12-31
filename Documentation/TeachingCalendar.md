# 教学周与日期接入

## 通过已有登录客户端校准

```swift
let calendar = try await client.fetchTeachingCalendar()
```

```swift
let date = try AcademicDate(yyyyMMdd: "20261105")
let calendar = try await client.fetchTeachingCalendar(on: date)
```

## 一次校准后在本地换算

```swift
let week = try calendar.range(ofWeek: 10)
let monday = week.startDate.yyyyMMdd
let sunday = week.endDate.yyyyMMdd
```

```swift
let date = try AcademicDate(yyyyMMdd: "20261105")
let weekNumber = try calendar.week(containing: date)
```

```swift
let date = try calendar.date(inWeek: 10, on: .thursday)
let value = date.yyyyMMdd
```

## 低层接口

```swift
let calendar = try await TeachingCalendarService().fetchTeachingCalendar(
    on: try AcademicDate(yyyyMMdd: "20261105"),
    cookie: cookie,
    using: session
)
```

## 注意事项

校准后使用同一份日历做本地换算。学期外日期单独处理，教学周换算不包含节假日调休。
