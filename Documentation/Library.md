# 图书馆只读接口接入

## 按图书馆目标续登

```swift
let stats = try await client.fetchLibraryStatistics()
let requests = try await client.fetchLibraryRequests()
let fines = try await client.fetchLibraryFines()
let booklists = try await client.fetchLibraryBooklists()
if let id = booklists.first?.id {
    let books = try await client.fetchLibraryBooklistBooks(id: id)
}
```

## 注意事项

复用学校会话。借阅数据按账号隔离，查询失败时保留上次成功结果。
