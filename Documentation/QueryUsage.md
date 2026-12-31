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

向 `WUSTOperation.perform` 提供诊断回调时，使用 `event.expected` 和 `event.actual` 对比正文类型。字段校验事件还可提供 `expectedField`、`actualField` 和 `failure?.fieldPath`。例如要求对象时收到布尔值会报告 `.object` 和 `.boolean`。属性为 `nil` 表示没有采集类型，字段缺失和显式空值分别使用 `.missing`、`.null`。

捕获 `WUSTFailure` 后，可直接读取 `expectedField` 和 `actualField`。超星通知分页失败时，通过 `inboxReason`、`inboxPage` 定位错误，无需保存游标。课程任务返回部分结果时，逐项检查 `missingLists` 中的 `failureReason` 和 `fieldPath`，不要把未读到的任务标记为已完成。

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

### 有上限地读取多页

`fetchAllItems(operation:maximumPages:using:)` 从已有结果开始，页数上限包含当前页。仅在需要完整列表时使用。游标重复、无法确认下一页或达到上限时抛出错误，调用方仍可展示手中已有的第一页。分页接口不提供跨页快照，读取期间数据发生变化时应从第一页重新查询。

```swift
func currentLoans(using client: WUSTLoginClient) async throws -> [LibraryLoan] {
    let first = try await client.fetchLibraryCurrentLoans(pageSize: 20)
    return try await first.fetchAllItems(operation: .libraryPage, maximumPages: 10) { cursor in
        guard case .page(let number) = cursor else { throw PagingError.unconfirmed }
        return try await client.fetchLibraryCurrentLoans(page: number, pageSize: 20)
    }
}
```

### 按固定条件查询流水

`CampusCardReadSession` 与 `CampusCardClient` 都提供 `fetchTransactions(query:page:)`。前者在同账号内复用刷新任务，后者只使用现有凭证。普通流水使用 `fetchTransactionTypes()` 返回的类型。查询余额流水时从同一份 `fetchBalanceFilters()` 结果中选择账户和类型。日期范围按上海时区包含首尾两天，跨月翻页请显式指定范围。

```swift
func transactions(using session: CampusCardReadSession, type: CampusCardTradeType,
                  dates: ClosedRange<Date>) async throws -> [CampusCardTransaction] {
    let query = CampusCardTransactionQuery(type: type, in: dates, pageSize: 10)
    return try await CampusCardTransactionPage.fetchAllTransactions(maximumPages: 5) { page in
        try await session.fetchTransactions(query: query, page: page)
    }
}
```

`fetchAllTransactions` 从第 1 页开始。页数超预算时返回 `.partial`。总数或每页条数变化、页码不符、重复流水号会返回 `.inconsistent`。缺少流水号时，同一天同商户的相同金额可以对应多笔真实交易，全部保留。失败时不要将部分记录作为月度汇总。

| 业务值 | 读取与转换 |
| --- | --- |
| 校园日期 | `NoticeSummary.publicationDay`、`CampusCardTransaction.transactionDay`、`LibraryLoan.loanDay` 和 `LibraryLoan.dueDay` 使用 `AcademicDate`。用 `serviceDay` 生成 yyyy-MM-dd。仅接受完整的 yyyy-MM-dd 或 yyyyMMdd。带时分秒的时间点使用 `Date`，需要校园日期时调用 `try AcademicDate(date:)`。 |
| 人民币 | `CampusCardTransaction.money` 保留消费的负号。程序价格与账单金额分别用 `SmartLaundryProgram.money` 和 `SmartLaundryBill.money`。读取 `yuan` 得到十进制元。金额有不足一分的尾数或超出整数范围时，`exactFen` 返回 nil，不能用零代替。 |
| 业务标识 | 一卡通流水、书单、订单和账单的 `identifier` 保留原始字符串及前导零。资源类型由 `WUSTIdentifier<Resource>` 区分。存储时仍需按账号分区，不要输出 `rawValue`。 |

`CampusCardPaymentLimits.perTransactionMoney` 和 `dailyMoney` 分别表示单笔和每日限额。电表的 `balanceMoney` 只包含实返余额。服务仅返回余量和单价时，可另行显示 `estimatedBalanceMoney` 并注明估算。`cardBalanceMoney` 是一卡通余额。`CampusCardBalanceAccount.balanceMoney` 是筛选账户余额，`CampusCardTransaction.balanceMoney` 则是单笔交易后的余额。

书单元数据调用 `fetchLibraryBooklistInfo(identifier:)`，书目查询使用同一个 `LibraryBooklist.identifier`。按资源类型传入 `identifier` 可以在编译时区分书单号与不同平台的订单号。创建支付后未取得回执时，优先查询原订单。若缺少标识，请先恢复原记录，避免重复提交。

```swift
func checkOrder(_ binding: LaundryPaymentBinding, using service: LaundryOrderService,
                credential: LaundryCredential) async throws -> LaundryOrderSnapshot? {
    guard let id = binding.orderIdentifier else { return nil }
    return try await service.fetchOrderDetail(identifier: id, credential: credential)
}

func firstBooks(in booklist: LibraryBooklist, using client: WUSTLoginClient) async throws -> LibraryPage<LibraryRecord>? {
    guard let id = booklist.identifier else { return nil }
    return try await client.fetchLibraryBooklistBooks(identifier: id, page: 1, pageSize: 10)
}
```

`SmartLaundryDiscovery.fetchOrderDetail(identifier:credential:)` 接受 `SmartLaundryOrder.identifier` 或 `SmartLaundryBill.orderIdentifier`，不接受其他平台的订单标识。上述示例只有在缺少标识时返回 nil，查询失败会抛出错误。

服务返回的 `position` 表示当前页。使用 `fetchAllItems` 时，回调返回的页码或链接必须与请求一致。设备查询使用 `fetchDeviceDetails(_:credential:)` 和 `fetchDeviceStatus(_:credential:)`。洗衣程序的 `decimalPrice`、`decimalDiscountPrice` 和 `decimalVIPDiscountPrice` 保留服务计费单位，不能直接当作订单扣款金额。

## 按 WUSTFailure.recovery 恢复

有副作用的调用先查看 `submissionOutcome`。`notSubmitted` 表示发出前已停止，`rejected` 表示收到明确拒绝，`unknown` 表示先查询原订单或设备再决定下一步。只读查询的该属性为 nil。设备的 `availability` 区分空闲、占用、离线、故障、停用和未知。未知状态不能用于判断可启动。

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

## 选择查询接口

| 服务 | 入口和使用边界 |
| --- | --- |
| 身份认证 | 同一账号共用 WUSTLoginClient。用 restoreSchoolSSOSession 恢复已有登录，再按目标服务换票。子系统认证失败不能单独证明校园登录失效。 |
| 教务 | fetchAcademicTerms、fetchTimetable、fetchTeachingCalendar、fetchGrades、fetchExamSchedule、fetchCreditProgress 和 fetchTrainingPlans 使用教务会话。查询时传入服务返回的学期标识。 |
| 培养方案 | 多份方案使用 `fetchTrainingPlans()`。只有确定唯一方案时才使用 `fetchTrainingPlan()`。合并单元格可用 `cell(atRow:column:)` 按零起始下标查找。 |
| 教学评价 | 依次读取批次、课程和表单。会话更换后重新读取课程。保存草稿与正式提交是不同操作，正式提交前需用户确认，回执丢失时先核对课程的提交状态。 |
| 学籍和个人中心 | fetchStudentInfo、fetchStudentDisplayProfile、fetchStudentAvatar 各自返回对应资料。fetchIdentityQRCode 返回的身份码不要写入长期缓存。 |
| 第二课堂 | fetchSecondClassTranscript 读取成绩单，保留十进制学分和服务端类别。 |
| 图书馆 | fetchLibraryDashboard 用于概览。借阅、即将到期、预约和费用分别使用 fetchLibraryCurrentLoans、fetchLibraryOverdueSoon、fetchLibraryRequests 和 fetchLibraryFines。 |
| 通知 | NoticeService.fetchPage 需要指定 NoticeSource 和对应会话。fetchDetail 读取正文，fetchPDF 受下载上限限制。 |
| 校车 | fetchCampusShuttleSchedule 读取校车安排。已有渲染结果可传给 CampusShuttle.parseRenderedSchedule。 |
| 一卡通 | `fetchCardBalance()` 以 `WUSTMoney` 返回余额，`cardBalance()` 保留十进制元。用 electricityLocations 逐级选房，再用 electricity(at:) 读取选中位置。选房查询不会修改绑定。 |
| 超星 | `fetchChaoxingAssignmentNotices` 读取通知。`WUSTLoginClient.fetchCourseTasks()` 读取超星课程任务，也可使用 `fetchChaoxingCourseTasks()`。不要把通知数量当成未完成任务总数。 |
| WE Learn | `fetchCourseTasks()` 读取当前账号的待办，兼容入口为 `pendingTasks()`。没有截止时间时 deadline 为空。 |
| 智慧树 | `fetchCourseTasks()` 分别读取共享课和翻转课。检查 `isComplete` 及 `issues`，某一列表读取失败时保留其他成功列表。 |
| 希冀 | `fetchCourseTasks()` 返回课程任务的起止时间，展示时按调用方时区格式化，不将截止日期当作提交记录。 |
| PTA | 先用 `fetchBoundStudents()` 核对账号绑定，再用 `fetchCourseTasks(includeClosed:)` 查询本校题集。默认不包含已结束题集。 |
| 雨课堂 | prepareYuketangSession 后用 isLoggedIn 检查站点登录状态。该检查不返回课程列表。 |
| 洗衣门店与设备 | `LaundryDeviceService.fetchInventory(for:)` 可能只取得空闲机器，`allDevices == nil` 表示缺少完整名单。设备状态仅对查询时刻有效，启动前重新获取选项。 |
| 自助洗衣订单 | `SmartLaundryDiscovery.fetchRunningOrders(credential:)` 读取当前订单，历史订单通过 `fetchHistoryOrders(credential:page:size:)` 分页读取。查询历史不会触发支付或启动。 |
| 淋浴与结算 | 通过 `fetchPaymentStatus(orderID:credential:)` 核对结算订单。支付准备与付款确认分开处理，支付入口返回不代表扣款成功。 |
| 生活设备 | UtilityClient.details 用于读取支付方式，status 用于状态查询。paymentCodes 保留原始值，只有 payments 中的方式可选。状态未知时禁止启动。 |

## 用 WUSTErrorCode 查找失败原因

比较枚举值，持久化时使用 `rawValue`。提示文字可能随本地化更新。下一步操作从 `WUSTFailure.recovery` 读取。

| rawValue | 枚举值 | 含义 |
| --- | --- | --- |
| `auth.001` | `.credentials` | 账号或密码错误。 |
| `auth.002` | `.frozen` | 账号已冻结或锁定。 |
| `auth.003` | `.challengeExpired` | 本次验证已过期。 |
| `auth.004` | `.wrongCode` | 验证码不正确。 |
| `auth.005` | `.unavailableMethod` | 当前验证方式不可用。 |
| `auth.006` | `.sendFailed` | 学校未确认发送验证码。 |
| `auth.007` | `.incomplete` | 登录未完成。 |
| `auth.008` | `.sliderRejected` | 滑块校验未完成。 |
| `auth.009` | `.passwordRejected` | 新密码未通过学校校验。 |
| `auth.010` | `.staleStep` | 当前验证步骤已失效。 |
| `auth.011` | `.codeRequired` | 需要输入验证码才能继续登录。 |
| `auth.012` | `.otpLimit` | 动态码验证次数已达上限，请改用其他可用方式。 |
| `auth.013` | `.captchaRequired` | 需要完成图形验证。 |
| `auth.014` | `.localKeyUnavailable` | 本机无法使用该通行密钥。 |
| `auth.015` | `.passkeyUnavailable` | 当前无法使用通行密钥登录。 |
| `business.001` | `.input` | 请检查输入参数。 |
| `business.002` | `.denied` | 服务拒绝了本次操作。 |
| `business.003` | `.unavailable` | 当前服务或功能不可用。 |
| `business.004` | `.unconfirmed` | 未确认操作结果，请先查询状态，勿重复提交。 |
| `business.005` | `.agreementRequired` | 免密协议未生效，请检查签约状态。 |
| `card.001` | `.accessExpired` | 一卡通访问凭证已过期。 |
| `card.002` | `.noRefresh` | 缺少一卡通刷新凭证。 |
| `card.003` | `.refreshRejected` | 一卡通刷新凭证被拒绝。 |
| `card.004` | `.missingBalance` | 未获取到有效的校园卡余额。 |
| `card.005` | `.rejected` | 一卡通拒绝了请求。 |
| `card.006` | `.noRoom` | 未绑定宿舍房间。 |
| `card.007` | `.noReading` | 未获取到有效读数。 |
| `card.008` | `.cardPassword` | 一卡通密码验证失败。 |
| `data.001` | `.empty` | 服务返回空白内容。 |
| `data.002` | `.unexpectedContent` | 响应内容类型不符合预期。 |
| `data.003` | `.missing` | 响应缺少必要字段。 |
| `data.004` | `.null` | 必要字段为 null。 |
| `data.005` | `.type` | 响应字段类型不匹配。 |
| `data.006` | `.format` | 响应格式错误。 |
| `data.007` | `.inconsistent` | 返回数据不一致。 |
| `data.008` | `.partial` | 列表数据不完整。 |
| `data.009` | `.invalidImage` | 图片数据无效。 |
| `data.010` | `.ambiguous` | 存在多个匹配项，请重新选择。 |
| `http.001` | `.http` | 服务返回异常状态。 |
| `http.401` | `.unauthorized` | 请求未通过身份验证。 |
| `http.403` | `.forbidden` | 服务拒绝访问。 |
| `http.429` | `.limited` | 请求过于频繁，请稍后再试。 |
| `http.500` | `.server` | 服务器暂时不可用。 |
| `net.001` | `.network` | 网络连接失败。 |
| `net.002` | `.timeout` | 请求超时。 |
| `net.003` | `.redirect` | 服务返回了非预期跳转。 |
| `net.004` | `.tooLarge` | 响应超出大小限制。 |
| `net.005` | `.proxyConflict` | IPv4 模式与已有代理配置冲突。 |
| `net.006` | `.ipv4Unavailable` | 当前无法建立 IPv4 通道。 |
| `sdk.001` | `.unexpected` | 操作未完成，请提供诊断编号。 |
| `service.001` | `.maintenance` | 服务正在维护。 |
| `service.002` | `.loginPage` | 接口意外返回登录页。 |
| `service.003` | `.gateway` | 需要在官方页面完成验证。 |
| `session.001` | `.expired` | 子系统会话已失效。 |
| `session.002` | `.accountMismatch` | 会话与当前账号不匹配。 |
| `session.003` | `.busy` | 前一次操作尚未完成。 |
| `session.004` | `.siteLogin` | 子系统返回了登录表单，请恢复该服务的会话。 |
| `session.005` | `.teachingUnavailable` | 尚未建立教务系统会话。 |
| `session.006` | `.staleSession` | 本次会话已被替换，请重新加载。 |
| `storage.001` | `.saveFailed` | 新凭证仅在本次会话中可用，保存失败。 |
| `storage.002` | `.storageUnavailable` | 无法访问已保存的凭证。 |
