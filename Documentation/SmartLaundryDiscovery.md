# 自助洗衣附近洗衣房

```swift
let service = SmartLaundryDiscovery()
let credential = try SmartLaundryCredential(token: token)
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
- 选店后调用 `fetchMachineGroups`，返回各机型的空闲数、总数和正数等待分钟数，可能包含烘干机等其他设备。两次请求的统计时间可能不同。没有逐台机号或单机剩余时间。

## 从附近列表直接读取分类

fetchNearbyStores 和 fetchNearbyStorePage 都返回带 storeInfo 的门店。展示分类无需追加网络请求。每行保留 category、可选 name、idle（access）和 total（num）。按服务端顺序展示，同类可能出现多行，不能把 category 当作唯一 ID 或 deviceTypeId。仅有一条未命名的洗衣分类时可只展示门店汇总。其他设备缺少有效数量时跳过该行，洗衣分类数量无效仍报告解析错误。

## 凭据恢复与同步

`SmartLaundryCredential` 支持 Codable。调用方可将登录结果整体编码后交给已有的加密存储和同步层。编码结果含明文令牌，不应记录到日志或直接写入云端。WF 不负责存储、同步或延长令牌有效期。

```swift
let bytes = try JSONEncoder().encode(credential)
// 从加密存储或云端取回并解密后再解码
let restored = try JSONDecoder().decode(SmartLaundryCredential.self, from: bytes)
let nearby = try await SmartLaundryDiscovery().fetchNearbyStores(credential: restored)
```

短信登录生成的凭据会保存登录请求使用的随机 mobileID，恢复后自动用于 x-mobile-id。仅有 token 的凭据也可解码，使用当前服务实例的随机 ID。服务端是否强制绑定该 ID 尚未验证。若查询返回 loginRequired，应重新登录。

## 按机型查看门店统计

需要额外的 deviceTags 机型明细时，可单独调用 `try await service.fetchStoreMachineGroups(storeID: store.id, credential: credential)`。该方法按机型统计，waitMinutes 为空。需要预约等待信息时仍使用原有 fetchMachineGroups。两条路径均原样抛出业务拒绝，不在 1614 后切换接口或更换身份重试。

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
- SmartLaundryOrder.id 是订单 ID。deviceNo 保留服务端机号，deviceID 仅在响应实际提供 deviceId 时透传。不能用机号、序列号、订单号或分类编号替代设备 ID。
- status 和 statusRemark 是订单状态。自洁中（30）或运行中（40）且未标记暂停时，用 observedAt 加正数 remainingSeconds 估算结束时间。暂停标志缺失时 isPaused 为 nil。设备暂停、网络延迟或状态变化可能造成偏差，倒计时归零后应重新查订单。

## 扫码下单与第三方钱包

scanWasher 仅接收支持的洗衣机设备码，按扫码结果查询洗衣模式。核对门店、机号和模式后由用户明确确认一次 createWasherOrder。保留返回的订单号，重新扫码如已有订单则用 existingOrderID 继续，避免重复下单。请求超时先查本人订单。

fetchBill 校验订单关联设备并取服务端应付金额（分）。核对模式及金额后才可由用户明确触发 prepareWalletPayment。此 GET 有交易副作用，禁止预取或自动重试，不请求免密签约扣款。openCashier 的字符串只传给第三方钱包 SDK，不写日志、不保存。checkStatus、SDK 回调和回到前台均应查询 isPaymentConfirmed 或重新核对 payFlag。未确认时不要视作已付款。付款后可能仍需在自助洗衣官方客户端蓝牙启动。

## 蓝牙启动

iOS 宿主需要配置 NSBluetoothAlwaysUsageDescription。扫码后先检查 washer.supportsBluetoothStart，付款成功且用户在机器旁明确确认后，调用 `try await service.startBluetoothWasher(washer, orderID: id, credential: credential)`。没有自动启动或自动重试。订单必须属于该设备且 payFlag 为 1、status 为 20。在写入前后取消或断线时，请重新查询订单并看机身状态。

启动结果不确定时，先回查订单并核对机器状态。
