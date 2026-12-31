# 分页查询与错误处理

## 从已有会话读取数据

同一账号复用同一个 `WUSTLoginClient`。调用方可提供诊断 ID 串联一次用户操作。这里只记录错误码和诊断 ID，避免写出响应、请求参数、订单和凭证。

```swift
import Foundation
import WUSTFoundation

func loadCredits(using client: WUSTLoginClient) async throws -> CreditProgress {
    do {
        return try await WUSTOperation.credits.perform(diagnosticID: UUID()) {
            try await client.fetchCreditProgress()
        }
    } catch let failure as WUSTFailure {
        print(failure.code.rawValue, failure.diagnosticID)
        throw failure
    }
}
```

学分查询默认隐藏要求和已获学分同时为零的分类。需要完整分类时传入 `includeAllGeneralElectives: true` 和 `includeAllCourseCategories: true`。成绩、考试和学分接口只返回能够完整解析的一份结果。表头不明确或检测到未取完的分页时，保留上次成功结果并提示刷新。

## 使用 WUSTPage

读取 `items` 获取当前页内容，按 `next` 决定下一步。数字页从 1 开始。调用下一页时保留原账号、筛选条件和每页条数。只对同一次查询复用分页信息。

```swift
func nextNoticePage(after page: NoticePage, using session: URLSession) async throws -> NoticePage? {
    switch page.next {
    case .url(let url):
        return try await NoticeService().fetchPage(source: page.source, at: url, using: session)
    case .end:
        return nil
    case .failed(let error):
        throw error
    case .unknown, .page:
        throw PagingError.unconfirmed
    }
}

enum PagingError: Error { case unconfirmed }
```

| 返回值 | 使用方式和限制 |
| --- | --- |
| LibraryPage | 将 `.page` 的数值传回原查询。无分页包装的数组视为完整列表。 |
| CampusCardTransactionPage | `items` 对应 `records`。金额使用 Decimal，单位为元。日期范围按上海时区计算。 |
| NoticePage | 只使用服务返回的同源栏目链接。页码窗口无法确认总数时，`totalPages` 可能为空。遍历时记录已访问链接，发现循环即停止。 |
| LaundryShopPage、LaundryWasherPage、LaundryOrderPage | 按 `.page` 加载。标识符保留字符串中的前导零。设备未知状态可从 `state` 取出原始码。 |
| SmartLaundryStorePage | 探测下一页失败时本页仍可显示。`.unknown` 表示无法确认是否还有下一页。 |

## 按 WUSTFailure.recovery 恢复

| 典型代码 | 调用方处理 |
| --- | --- |
| net.002、http.429、service.001 | 仅在返回 retryLater 且操作可重放时稍后重试。尊重服务端等待时间。 |
| data.001–data.007 | 区分空响应、内容异常、缺失、空值、类型、格式、数据冲突。用 fieldPath 定位字段。不要把失败写入空列表缓存。 |
| auth.011、auth.013 | 按 enterCode 继续已有验证流程。 |
| session.003 | 等待正在进行的操作完成。 |
| business.002 | 业务拒绝，显示本地化描述。 |
| business.004 | 按 checkResult 查询原订单或设备状态。不要自动重复提交。 |

恢复策略以本次调用的 `recovery` 为准。同一网络错误发生在写入时可能需要核对结果。遇到 `retrySaving` 时保留内存中的新凭证，只重试保存。遇到 `CancellationError` 时退出当前任务。

## 查询原订单

- `LaundryDeviceStartService.fetchStartStatus(orderID:credential:)` 与 `ShowerPaymentService.fetchPaymentStatus(orderID:credential:)` 分别查询启动和结算状态。预支付准备失败后保留 `pendingPayment`，核对原单后才允许用户继续操作。
- `SmartLaundryDiscovery.fetchBill(orderID:washer:credential:)` 返回有效账单时，检查 `paymentMethodFailure` 区分查询失败与没有可用渠道。金额字段 `amountFen` 的单位是分。收到 `.checkStatus` 后调用 `isPaymentConfirmed(orderID:credential:)`，返回 false 仅表示尚未确认。
- 并发互斥只在本进程调用执行期间生效。跨设备或进程重启后，以服务器原订单为准。
