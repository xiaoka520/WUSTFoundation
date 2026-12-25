# U 净附近洗衣房

在包根目录用完整 Xcode 工具链运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run WUSTLaundryDemo`，选择 5。坐标留空时采用武汉科技大学黄家湖校区的查询中心，其他位置按纬度、经度顺序输入。可选填店名关键词。

输入手机号并回车会请求发送登录短信。也可输入 `t` 并在终端隐藏输入已有的 U 净令牌。Demo 仅在本次查询过程中使用凭据。请勿把令牌写进源码或日志。

```swift
let service = UJingDiscovery()
let credential = try UJingCredential(token: token)
let stores = try await service.fetchNearbyStores(credential: credential)
if let store = stores.first {
    for row in store.storeInfo where row.isWasher {
        if let name = row.name { print(name) }
        print(row.idle, row.total)
    }
}
```

- 门店查询默认半径 2000 米，每页请求 50 家。传入 latitude、longitude、radiusMeters、page 和 keyword 可自定义查询。经纬度由调用方提供，库不申请定位权限。
- 门店按响应顺序返回，同页按 ID 去重，汇总 storeInfo 中 category 为 1 的洗衣机。无洗衣机统计的门店会被过滤，因此本页条数不能用于判断是否还有下一页。
- 选店后请求 devices/reserve，返回各机型的空闲数、总数和正数等待分钟数，可能包含烘干机等其他设备。两次请求的统计时间可能不同。没有逐台机号或单机剩余时间。
- 未登录实测返回 401。已登录响应按公开实现和本地模拟数据适配，仍需真实账号核验。

接口参考 [ujing-mini](https://github.com/baijuqi/ujing-mini)、[liteU 查询实现](https://github.com/jalenzz/liteU/blob/main/Sources/App/UjingClient.swift) 和 [SchedR 门店查询](https://github.com/LZXQ7/SchedR/blob/main/app/src/main/java/com/schedule/rachelding/data/ujing/UJingApi.kt)。

## 从附近列表直接读取分类

fetchNearbyStores 和 fetchNearbyStorePage 都返回带 storeInfo 的门店。展示分类无需追加网络请求。每行保留 category、可选 name、idle（access）和 total（num）。按服务端顺序展示，同类可能出现多行，不能把 category 当作唯一 ID 或 deviceTypeId。仅有一条未命名的洗衣分类时可只展示门店汇总。其他设备缺少有效数量时跳过该行，洗衣分类数量无效仍报告解析错误。

[SchedR 的列表解析](https://github.com/LZXQ7/SchedR/blob/main/app/src/main/java/com/schedule/rachelding/ui/ujing/UJingViewModel.kt#L2379-L2384) 使用 name、access、num。[liteU 的汇总](https://github.com/jalenzz/liteU/blob/main/Sources/Shared/Models.swift#L101-L107) 使用 category 1。未确认附近列表是否提供 waitTime 或其单位，仅透传实际存在的非负整数，缺失为 nil，不应按分钟展示。测试中的 waitTime 是合成数据。

## 门店详情异常排查

按 [liteU](https://github.com/jalenzz/liteU/blob/main/Sources/App/UjingClient.swift) 的方式，将附近列表的 id 作为 storeId 请求 devices/reserve。若业务成功但 devices、device 或 free/total 结构无效，使用相同登录态和门店 ID 再查询一次 app/washer/store/info，按 data.deviceTags 的 idleNum、totalNum 展示整店机型统计。该路径参考 [SchedR](https://github.com/LZXQ7/SchedR/blob/main/app/src/main/java/com/schedule/rachelding/ui/ujing/UJingViewModel.kt)，不推算等待时间。合法空数组保持为空。网络、HTTP、鉴权、业务错误直接返回。

复现时仅记录 UJingError 类型及数字状态码，或 URLError.code。解析失败时可在系统控制台过滤 subsystem 为 WUSTFoundation、category 为 Parsing 的 UJingDiscovery.swift 日志，仅需其中的接口名和字段路径。不要附带完整 URL、原始错误对象、请求头、响应正文、门店 ID、位置或登录信息。

## 凭据恢复与同步

`UJingCredential` 支持 Codable。调用方可将登录结果整体编码后交给已有的加密存储和同步层。编码结果含明文令牌，不应记录到日志或直接写入云端。WF 不负责存储、同步或延长令牌有效期。

```swift
let bytes = try JSONEncoder().encode(credential)
// 从加密存储或云端取回并解密后再解码
let restored = try JSONDecoder().decode(UJingCredential.self, from: bytes)
let nearby = try await UJingDiscovery().fetchNearbyStores(credential: restored)
```

短信登录生成的凭据会保存登录请求使用的随机 mobileID，恢复后自动用于 x-mobile-id。仅有 token 的凭据也可解码，使用当前服务实例的随机 ID。服务端是否强制绑定该 ID 尚未验证。若查询返回 loginRequired，应重新登录。

## 按机型查看门店统计

需要额外的 deviceTags 机型明细时，可单独调用 `try await service.fetchStoreMachineGroups(storeID: store.id, credential: credential)`。它仅请求已授权的 app/washer/store/info，从 deviceTags 读取统计，waitMinutes 为空。需要预约等待信息时仍使用原有 fetchMachineGroups。两条路径均原样抛出业务拒绝，不在 1614 后切换接口或更换身份重试。

没有可靠资料说明 1614 的具体含义。旧版错误无法区分最初的 devices/reserve 请求与结构异常后发出的门店信息请求。新版系统日志可按 subsystem WUSTFoundation 和 category UJing 查找 Rejected 记录，只含固定接口路径与业务码。

## 附近门店翻页

```swift
let first = try await service.fetchNearbyStorePage(credential: credential)
if let number = first.nextPage {
    let next = try await service.fetchNearbyStorePage(
        credential: credential, page: number, excludingStoreIDs: Set(first.stores.map(\.id)))
    print(next.stores.count)
}
```

- 沿用原有搜索参数。rawCount 为当前原始条数，stores 为过滤去重后的结果。旧 fetchNearbyStores 仍只请求一页。
- 新接口不依赖未经确认的总数字段或服务端是否按请求大小返回满页。每次额外查看最多 3 页，遇到新洗衣房才返回 .available 和 nextPage。页码可能跳过仅含其他设备或已见门店的页。当前页即使无可见门店也要检查 continuation。
- 原始空页为 .end。重复 ID 集合或达到查看上限为 .unknown，不能断言已经到末页。后续请求失败时 .failed 或 .networkFailure 保留错误，当前页仍可展示。当前页请求失败或任务取消会抛出错误。
- 传入同一搜索中此前各页的门店 ID，返回上一页时使用访问历史，切换搜索时清空历史。服务端数据可能变化，再次加载时结果可能与预查时不同。

## 本人洗衣订单

```swift
let running = try await service.fetchRunningOrders(credential: credential)
let history = try await service.fetchHistoryOrders(credential: credential, page: 1, size: 10)
if let order = running.first {
    let refreshed = try await service.fetchOrderDetail(orderID: order.id, credential: credential)
    if let end = refreshed.estimatedEndTime { print(end) }
}
```

- 复用当前登录态，仅读取本人订单。运行中查询先取 orders/running，再按不同订单 ID 顺序查询详情。详情 ID 必须与请求一致，任一请求失败会抛错。历史订单按页请求 orders/history，页码从 1 开始，无已确认的总页数。
- UJingOrder.id 是订单 ID。deviceNo 保留服务端机号，deviceID 仅在响应实际提供 deviceId 时透传。该字段的可用性尚未实测。不能用机号、序列号、订单号或分类编号替代设备 ID。
- status 和 statusRemark 是订单状态。自洁中（30）或运行中（40）且未标记暂停时，用 observedAt 加正数 remainingSeconds 估算结束时间。暂停标志缺失时 isPaused 为 nil。设备暂停、网络延迟或状态变化可能造成偏差，倒计时归零后应重新查订单。
- 订单不能代表门店全部设备。附近列表仍只提供分类统计。接口和字段参考 [liteU 订单请求](https://github.com/jalenzz/liteU/blob/main/Sources/App/UjingClient.swift)、[倒计时规则](https://github.com/jalenzz/liteU/blob/main/Sources/Shared/Models.swift) 和 [ujing-mini 订单详情示例](https://github.com/baijuqi/ujing-mini/blob/main/docs/U净协议逆向报告.md)。仅用模拟响应测试。

## 扫码下单与支付宝

scanWasher 仅接收小天鹅 Ujing 设备码，按扫码结果查询洗衣模式。核对门店、机号和模式后由用户明确确认一次 createWasherOrder。保留返回的订单号，重新扫码如已有订单则用 existingOrderID 继续，避免重复下单。请求超时先查本人订单。

fetchBill 校验订单关联设备并取服务端应付金额（分）。核对模式及金额后才可由用户明确触发 prepareAlipay。此 GET 有交易副作用，禁止预取或自动重试，不请求免密签约扣款。openCashier 的字符串只传给支付宝 SDK，不写日志、不保存。checkStatus、SDK 回调和回到前台均应查询 isPaymentConfirmed 或重新核对 payFlag。未确认时不要视作已付款。付款后可能仍需在 U 净官方客户端蓝牙启动。

接口依据 [ujing-mini](https://github.com/baijuqi/ujing-mini/blob/main/app/app/src/main/java/online/ujing/mini/net/UjingApi.kt) 与 [campus-daily](https://github.com/JasonBeam/campus-daily/blob/main/Packages/Core/Sources/Core/Laundry/UjingClient.swift)。仅用模拟交易验证，未进行真实支付。

## 蓝牙启动

iOS 宿主需要配置 NSBluetoothAlwaysUsageDescription。扫码后先检查 washer.supportsBluetoothStart，付款成功且用户在机器旁明确确认后，调用 `try await service.startBluetoothWasher(washer, orderID: id, credential: credential)`。没有自动启动或自动重试。订单必须属于该设备且 payFlag 为 1、status 为 20。在写入前后取消或断线时，请重新查询订单并看机身状态。

- Nordic（1）读取设备特征，向 U 净请求本次订单的启动指令，再回报状态。Cypress（5）接收并确认设备数据包，上报后只转发服务端返回的启动包。参考 [NordicWasher](https://github.com/baijuqi/ujing-mini/blob/main/app/app/src/main/java/online/ujing/mini/ble/NordicWasher.kt) 和 [CypressWasher](https://github.com/baijuqi/ujing-mini/blob/main/app/app/src/main/java/online/ujing/mini/ble/CypressWasher.kt)。
- 扫描仅匹配厂商或服务广播中包含完整地址的设备（正序或倒序），随后发现指定模块的 GATT 服务。不使用地址尾号、名称或信号强度替代。匹配策略尚未在真实设备上验证，若设备不广播完整地址将无法连接。广播匹配本身不提供身份认证。
- 只在订单回查确认后返回结果。21、22、24 表示启动过渡状态，30 为自洁，40 为运行。uncertain 表示结果未确认，应先核对状态。没有将蓝牙写入成功视为机器已经运转。
