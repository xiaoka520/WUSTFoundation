# 一卡通与宿舍电费

watchOS 11 及以上可使用相同的一卡通登录、余额和宿舍电费查询接口。手表使用随包预编译的模型，识别失败时可手动输入验证码。已有有效会话时请复用客户端或恢复会话快照。

可直接嵌入 `CampusCardNativeLoginView(account: studentID) { client in … }`。如需自定义界面，使用下方同一套 API。

登录面板用原生控件。初次展示、点击图片换一张或提交失败时，重新获取 challenge 并清空验证码。验证码图片与 challenge 一一对应。按一次登录只提交一次，请勿自动重试。

```swift
let challenge = try await CampusCardLogin.challenge()
// 显示 challenge.imageData，待用户填写后再提交
let client = try await challenge.login(account: studentID, password: cardPassword, captcha: code)
let balance = try await client.cardBalance()
let meter = try await client.electricity()
```

两个查询各自处理错误。未绑定房间也能单查卡余额。如果首页余额不可用，可展示电表响应中的 `meter.cardBalance`。电费按 `meter.address` 区分，`quantity` 单位为度，`price` 单位为元/度。优先显示实返 `balance`，缺失时可将 `estimatedBalance` 标为「估算」。缺失与 0 要分开。

启用会话恢复后，宿主将 `client.snapshot` 按账号存入本机钥匙串。重启时用 `CampusCardClient(snapshot:)` 直接查询，不提交密码。首次收到 `loginRequired` 时合并调用 `client.renewed()`，将新客户端的快照整体替换旧记录。仅换发时也收到 `loginRequired` 才回退密码登录。网络、服务和解析错误均保留凭证，不定时续期。退出或切换账号时一并清除快照。

电费和卡余额复用同一客户端。退出或切换账号时丢弃客户端及旧结果，取消进行中的请求。仅在 `CampusCardError.loginRequired` 时处理会话失效，不触发学校 CAS。WF 不持久化密码、验证码或令牌。

登录和开启人脸支付均要求 6 位 ASCII 数字，保留前导零。自定义输入框可用 `CampusCardLogin.passwordInput(_:)` 过滤，已保存的密码应通过 `CampusCardLogin.isValidPassword(_:)` 原样校验。

宿主需要记住密码时，可使用 `CampusCardNativeLoginView(account:onAuthenticated:content:)`。登录成功后回调提供客户端及本次提交的账号、密码。仅在用户启用后存到本机钥匙串，退出时清除。仅在没有可用令牌时使用新 challenge 的 `login(account:password:)`，由宿主合并并限制重试。不要记录凭据或请求正文。

## 余额明细

消费统计使用 `fetchTransactionTypes()` 和 `fetchTransactions(query:page:)`，金额自带符号，不按余额账户筛选。余额明细使用独立的账户及交易类型。两者覆盖的交易可能不同，不应合并累加。

复用已登录的 `CampusCardClient` 只读查询。账户和交易类型由学校返回，示例默认选择第一项。

```swift
let filters = try await client.fetchBalanceFilters()
if let account = filters.accounts.first, let type = filters.tradeTypes.first {
    let query = CampusCardTransactionQuery(type: type, account: account)
    let ledger = try await client.fetchTransactions(query: query)
    // account.balance 为该账户当前余额，ledger.records 中的 balance 为逐笔交易后的余额。
}
```

默认查询上海时区的当前自然月，第 1 页开始，每页 10 条。创建查询条件时可传入 `in: start...end`（两个 `Date`，含首尾两天）和 `pageSize`。读取单页时向 `fetchTransactions` 传入 `page`。翻页保持筛选条件和每页条数一致，切换条件后从第 1 页重新查询。返回的 `totalCount` 是符合条件的总条数。

每条记录含商户名称 `merchantName`、交易时间 `date` 和以元为单位的 `Decimal` 金额 `amount`，支出为负，收入为正。余额明细按服务端收支方向确定符号，还可读取交易科目 `summary`、创建时间 `createdAt`、交易单号 `transactionID` 和延时扣款标记 `isDelayed`。时间保留学校原文。缺失的余额不按零处理，无法解析的交易金额会抛出 `WUSTFailure`，字段路径指向 `amt`。请勿记录流水或交易单号到日志。

## 卡片失物招领

两个查询复用当前一卡通会话，保留学校返回的顺序。没有记录时返回空数组。查询失败时应显示错误，避免误报「未查询到」。

```swift
// 别人捡到我的卡。官方页面只展示第一条，WF 返回全部。
let notices = try await client.lostCardNotices()
// 我为他人登记过的卡。
let records = try await client.fetchPickupRecords()
```

丢卡查询从登录账号获取学工号，无需输入。每条通知包含发布时间 `publishTime`、领卡地址 `address`、联系人 `contactName` 和电话 `phone`。捡卡记录包含发布时间、失主姓名 `ownerName` 和学工号 `ownerID`。两项查询都不会挂失校园卡。

捡卡登记会向学校提交失主信息，失主可看到领卡地址和联系电话。仅在用户核对信息并确认发布后调用一次。

```swift
try await client.registerFoundCard(
    ownerName: nameOnCard, ownerID: idOnCard, address: pickupAddress, phone: contactPhone
)
```

四项均必填，去除首尾空白后按网页限制分别最多为 30、30、40、11 个 UTF-16 码元。学工号和电话按字符串传入，保留前导零。超时或取消后先查询捡卡记录，避免自动重复提交。不要把个人信息写入日志。

## 支付设置

复用已登录的 `CampusCardClient`。查询只读取一卡通资料和支付配置，金额单位为元。

```swift
let settings = try await client.paymentSettings()
let facePay = settings.facePayEnabled
let physical = settings.physicalCard
let virtual = settings.virtualCard
```

`facePayEnabled` 为 `nil` 时不显示开关，`false` 表示已关闭。两种卡分别返回单次限额 `perTransaction` 和每日限额 `daily`。卡片为 `nil` 时不提供对应的编辑入口。

仅在用户明确确认对应操作后调用下列方法。

| 操作 | 调用 |
| --- | --- |
| 单项回读 | 修改后用 `try await client.facePayEnabled()` 或 `try await client.paymentLimits(for: card)` 核对对应设置，隐藏项返回 `nil`。不要重放写请求。 |
| 开启人脸支付 | `try await client.enableFacePay(password: cardPassword)`，需要验证校园卡密码（6 位数字 0–9） |
| 关闭人脸支付 | `try await client.disableFacePay()` |
| 修改实体卡限额 | `try await client.updatePaymentLimits(for: .physical, perTransaction: single, daily: daily)` |
| 修改虚拟卡限额 | `try await client.updatePaymentLimits(for: .virtual, perTransaction: single, daily: daily)` |

每次提交同一张卡的两项金额，使用 `Decimal`，最多两位小数。提交后重新查询以显示学校保存的设置。遇到超时、取消或会话失效时先回读，避免自动重试写入。不要保存或记录支付设置验证时输入的密码。

## 默认表和手动添加的电表

`try await client.defaultElectricityPath()` 读取学校当前默认表的完整选择路径。将非空路径放在列表首位，其后追加手动选择的路径。同一客户端内用末级选项是否相等去重，不依赖显示名称。返回空数组表示没有绑定房间，网络或登录错误会抛出异常。刷新及加载已有默认表均无需调用绑定接口。

## 手动选择电表

首次调用 `try await client.electricityLocations()`。列表显示每个选项的 `name`，标题使用实际返回的 `kind`。学校可以跳过空层级，例如直接返回校区，或从楼栋跳到楼层。请勿自行拼接房号或推算另一块电表的编号。

```swift
// choice 为用户从上次结果中选中的 CampusElectricityLocation
if choice.isMeter {
    let reading = try await client.electricity(at: choice)
    // 展示 reading.address 和电表读数
} else {
    let children = try await client.electricityLocations(under: choice)
    // 展示下一级，空数组表示此处暂无可选项
}
```

每个选项携带所属路径，只在当前客户端有效。上一级改选时清空下级选项并丢弃旧请求结果。保留最终选项可刷新当前电表，切回默认时调用 `client.electricity()`。手选流程只读服务开关、地址列表及所选电表，不要求先成功读取默认房间，也不会修改绑定。服务端是否允许未绑定用户查询取决于学校权限。

手动选表后，可在本机按账号保存末级的 `bookmark`，只含定位标识和展示地址。重启或换会话后用 `try await client.electricityPath(for: bookmark)` 按标识重新匹配学校列表，取末级查电量。默认表始终以 `defaultElectricityPath()` 的结果为准。恢复书签不调用绑定接口。

## 保存学校默认电表

仅在用户明确选择将某一块电表设为学校默认值时调用。浏览选项、切换本地显示、同时查询多块电表和刷新读数仍使用上面的只读 API。

```swift
try await client.bindElectricity(at: choice)
```

仅使用当前客户端返回的末级选项。绑定后另查电量。

同一账号请串行提交，避免多次点击并发覆盖。不要将写入放入自动重试流程。遇到 `CampusCardError.bindingUnconfirmed` 或请求中途被取消时，学校可能已保存修改，先调用 `electricity()` 查看当前默认电表。登录会话更换后需用新客户端重新获取选项。
