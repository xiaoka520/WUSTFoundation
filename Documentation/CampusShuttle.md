# 校车时刻表

```swift
let schedule = try await client.fetchCampusShuttleSchedule()
```

## 注意事项

使用已登录的客户端。按乘车日期和方向筛选，查询失败时保留上次结果并标注更新时间。
