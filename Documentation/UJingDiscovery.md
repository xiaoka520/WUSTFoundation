# U 净附近洗衣房

在包根目录用完整 Xcode 工具链运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run WUSTLaundryDemo`，选择 5。坐标留空时采用武汉科技大学黄家湖校区的查询中心，其他位置按纬度、经度顺序输入。可选填店名关键词。

输入手机号并回车会请求发送登录短信。也可输入 `t` 并在终端隐藏输入已有的 U 净令牌。Demo 仅在本次查询过程中使用凭据。请勿把令牌写进源码或日志。

```swift
let service = UJingDiscovery()
let credential = try UJingCredential(token: token)
let stores = try await service.fetchNearbyStores(credential: credential)
if let store = stores.first {
    let groups = try await service.fetchMachineGroups(storeID: store.id, credential: credential)
    for group in groups {
        print(group.name, group.idle, group.total)
    }
}
```

- 门店查询默认半径 2000 米，每页请求 50 家。传入 latitude、longitude、radiusMeters、page 和 keyword 可自定义查询。经纬度由调用方提供，库不申请定位权限。
- 门店按响应顺序返回，同页按 ID 去重，汇总 storeInfo 中 category 为 1 的洗衣机。无洗衣机统计的门店会被过滤，因此本页条数不能用于判断是否还有下一页。
- 选店后请求 devices/reserve，返回各机型的空闲数、总数和正数等待分钟数，可能包含烘干机等其他设备。两次请求的统计时间可能不同。没有逐台机号或单机剩余时间。
- 未登录实测返回 401。已登录响应按公开实现和本地模拟数据适配，仍需真实账号核验。

接口参考 [ujing-mini](https://github.com/baijuqi/ujing-mini)、[liteU 查询实现](https://github.com/jalenzz/liteU/blob/main/Sources/App/UjingClient.swift) 和 [SchedR 门店查询](https://github.com/LZXQ7/SchedR/blob/main/app/src/main/java/com/schedule/rachelding/data/ujing/UJingApi.kt)。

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
