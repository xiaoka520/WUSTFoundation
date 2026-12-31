# 本科生课表接入

## 复用账号的登录客户端

```swift
let terms = try await client.fetchAcademicTerms()
```

## 让用户选择服务器提供的学期

```swift
let selectedTerm = terms.terms.first { $0.id == terms.selectedTermID }
```

## 获取整学期课表

将用户选定的学期作为 `chosenTerm`。以下两种调用任选其一。

```swift
let timetable = try await client.fetchTimetable(term: chosenTerm)
```

```swift
let timetable = try await client.fetchTimetable(
    term: chosenTerm,
    maxWeek: configuredMaxWeek,
    maxSection: configuredMaxSection
)
```

## 理解与筛选结果

```swift
let weekMeetings = timetable.meetings(inWeek: 8)
let mondayMeetings = timetable.meetings(inWeek: 8, on: .monday)
```

## 自行管理会话的低层入口

```swift
let service = TimetableService()
let terms = try await service.fetchAcademicTerms(cookie: cookie, studentID: studentID, using: session)
let timetable = try await service.fetchTimetable(
    term: chosenTerm,
    cookie: cookie,
    using: session
)
```

## 教室编号双向转换

```swift
ClassroomConverter.name(fromCode: "12206")    // "教一楼二区206"
ClassroomConverter.name(fromCode: "11C107")   // "教十一楼C区107"
ClassroomConverter.code(fromName: "教一楼二区206")  // "12206"
ClassroomConverter.code(fromName: "教十一楼C区107") // "11C107"
```

## 注意事项

使用返回的学期标识。没有默认学期时让用户选择。课表按账号和学期缓存，周次换算见 [教学日历](TeachingCalendar.md)。
