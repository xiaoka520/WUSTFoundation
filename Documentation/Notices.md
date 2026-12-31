# 学校通知接入

## 读取第一页与后续页面

```swift
let session = URLSession(configuration: .ephemeral)
let service = NoticeService()
let page = try await service.fetchPage(source: .academicAffairs, using: session)
```

```swift
if let nextURL = page.nextPageURL {
    let nextPage = try await service.fetchPage(
        source: page.source,
        at: nextURL,
        using: session
    )
}
```

## 日期规则

```swift
let policy = NoticeDatePolicy(excludedDates: ["1980-01-01"])
let service = NoticeService(datePolicy: policy)
```

```swift
let policy = NoticeDatePolicy(
    excludedDates: ["1980-01-01"],
    earliestDate: "2010-01-01",
    latestDate: nil
)
```

## 读取详情：优先纯文本

```swift
guard let item = page.items.first else { return }
let detail = try await service.fetchDetail(item, using: session)
```

## 原始 PDF 整体返回

```swift
if let document = detail.documents.first {
    let data = try await service.fetchPDF(document, using: session)
}
```

## 注意事项

仅在列表非空时读取详情。翻页沿用同一来源和日期策略。优先展示纯文本，按需下载 PDF。
