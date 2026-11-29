# 扫码设备、选择模式与支付启动

洗衣模块新增了 `LaundryDeviceStartService`，把二维码中的设备码解析为设备和模式，并按用户选择创建订单、获取所选方式的预支付参数。它复用已有的 `LaundryCredential`；登录及凭据保存见 [LaundryLogin.md](LaundryLogin.md)。

完整流程为：扫码 → 查询设备与模式 → 用户确认 → 创建订单 → 绑定服务端支付方式并申请预支付 → App 执行对应支付流程 → 查询服务端订单状态。

上游没有独立的“发送硬件启动命令”接口：它通过下单、支付完成设备使用流程。预支付返回成功只代表拿到了支付参数，不能据此显示设备已经运行。本次迁移验证使用模拟 HTTP 响应，未产生真实订单、支付或硬件启动。

## 1. 读取二维码并展示设备

App 自行实现相机扫码及权限提示，将扫码结果传入库。已有二维码图片也可以在本地通过 Vision 读取。

```swift
import WUSTFoundation

let service = LaundryDeviceStartService()

// scanText 来自相机扫码回调。
let code = try LaundryQRCode(scannedText: scanText)
let options = try await service.fetchOptions(qrCode: code, credential: credential)

// 展示 options.device.name、organizationName 和 options.modes，供用户选择。
// 每个 mode 包含 skuID、name、feature、price、discountPrice、unit 等信息。
```

若输入是图片：

```swift
let code = try LaundryQRCodeReader().read(imageData: imageData)
let options = try await service.fetchOptions(qrCode: code, credential: credential)
```

库仅提取二维码 URL 中大小写敏感的 `NQT` 参数，并进行一次 URL 解码，保留其中的 `+` 等字符。不访问二维码指向的地址，所有 API 请求都发送到固定的 `https://userapi.qiekj.com`。重复、空的 `NQT` 会报错；图片中存在多个不同的有效设备码时，抛出 `ambiguousQRCodes`，由 App 请用户重新对准目标设备。

`fetchOptions` 只查询，依次调用 `goods/scan/v2`、`goods/normal/details`、`goods/normal/skus`，不会创建订单。也可以分别调用 `resolveQRCode`、`fetchDetails`、`fetchModes`。

二维码返回的 `goodsID`、模式的 `skuID` 与原先空闲设备查询中的 `LaundryWasher.id` 不属于同一种 ID，不能混用。模式价格以字符串保留，便于展示，不能当作最终支付金额。`soldState`、`stockState` 保留服务端原值，本次没有凭空定义它们各数值的可用性含义。

## 2. 用户选择后创建订单、获取支付参数

App 应先展示设备、门店、模式和价格，支付方式取自设备详情的 `payTypes`：只有一种时自动使用，有多种时必须明确选择，空列表则拒绝下单。不能把列表第一项当作服务端默认方式，因为目前没有核实默认标记。并在用户明确选择和确认后调用以下方法。不要在扫码回调、页面加载或网络自动重试中调用。

```swift
// selectedModeID 必须来自刚才 options.modes 中用户选中的 skuID。
let prepared = try await service.prepareStart(
    options: options,
    modeID: selectedModeID,
    // 有多种方式时传入 paymentMethod: 用户选中的 LaundryPaymentMethod。
    credential: credential
)

// 立即保存 orderID，后续支付和订单查询都继续使用这一笔订单。
let orderID = prepared.trade.orderID
let paymentParameters = prepared.payment.prepayParameters
// 将 prepared.binding 编码保存，与订单一起恢复支付方式。
let bindingData = try JSONEncoder().encode(prepared.binding)
```

`prepareStart` 先检查模式是否属于本次设备、选中的支付方式是否在设备返回的列表中，然后依次调用：

| 接口 | 字段 |
| --- | --- |
| `trade/create` | `items`、`promotions` 的 JSON 字符串，以及登录 `token` |
| `pay/unify/prePay` | `orderNo` = 上一步返回的 **orderId**、`payType` = 本订单绑定的服务端支付方式编号、`token` |

单个 `items` 元素为 `amount: "1"`、`goodsId`、`num: "1"`、`skuId`、`soldType: "1"`。接口字段虽然叫 `orderNo`，这里使用的是 `orderId`，不能换成 `tradeNo`。

默认 `promotions` 为 `[]`。上游写死的活动编号 `3482` 没有作为默认值迁入。若 App 已从可靠的当前业务来源取得适用活动，可以显式传入 `LaundryPromotion`；`prepareStart` 会检查活动的 `organizationID` 与设备所属组织一致，不保证活动当前有效。

需要自行管理步骤时，使用 `createTrade(goodsID:modeID:promotions:credential:)` 与 `preparePayment(orderID:method:credential:)`。推荐一般接入使用 `prepareStart`，保留选中设备和模式之间的校验。

## 3. App 承担支付 UI 与回调

支付编号现在由服务端 `payTypes` 提供，`LaundryPaymentMethod(rawValue:)` 保留未知的非负编号；`LaundryPaymentMethod.alipayApp`（13）只是已核实的便利常量，不再是默认选项。可通过 `selectPaymentMethod(options:preferred:)` 在下单前校验选择，`prepareStart` 也会执行同样的校验。多种方式未选时抛出 `paymentMethodRequired`。

`prepared.binding` 包含订单 ID 和选中的支付方式，可以编码存储。继续已有订单时调用 `preparePayment(binding:credential:)`，不再默认回退支付宝。低层 `preparePayment(orderID:method:credential:)` 要求显式传入方式。绑定仅针对该订单，下次扫码重新读取当前配置，不进行跨设备或永久全局绑定。

库返回 `LaundryPayment` 中的 `gateway` 和不透明字符串 `prepayParameters`。App 必须根据绑定方式接入相应支付执行流程。**未知编号能传递，不表示该渠道已经完成接入，也不能据此命名为校园卡。** 当前预支付响应仍按上游已知的 `gateway` / `prepayParam` 结构解析；若其他渠道返回不同结构，会报错并保留订单绑定，需核对真实协议后补充。

宿主 App 需自行集成支付 SDK或其他官方支付流程、配置回调并处理用户取消、待确认、失败等状态；不能通过打印参数完成支付，也不要把参数当作普通 URL 打开。

下例中的 `payUsingAppSDK` 是 App 自己实现的适配方法，并非库提供的 API：

```swift
func payAndRefresh(
    prepared: LaundryPreparedDeviceStart,
    credential: LaundryCredential,
    payUsingAppSDK: (LaundryPaymentMethod, String) async throws -> Void
) async throws -> LaundryOrderSnapshot {
    try await payUsingAppSDK(prepared.binding.method, prepared.payment.prepayParameters)
    return try await LaundryDeviceStartService().fetchStartStatus(
        orderID: prepared.trade.orderID,
        credential: credential
    )
}
```

SDK 返回成功后仍要核对服务器订单。对于现有洗衣订单，`orderStatus == 2` 表示服务端运行状态，`3` 表示完成；其他状态保留原值供 App 处理。`fetchStartStatus` 使用既有 `order/detail`，返回 `LaundryOrderSnapshot`，洗衣订单满足条件时还有倒计时。它不提供设备物理启动的独立证明，也不为其他类型设备猜测状态含义。

若支付回调暂时未到或订单状态尚未更新，可以让用户查询同一订单，并采用有界轮询；不要重新创建订单。已有运行中洗衣机的持续监测仍可使用 `LaundryOrderMonitor`。相机、支付 SDK 及其设备支持范围由宿主 App 决定，不因 Swift 包能编译而自动获得跨设备支付能力。

## 4. 失败恢复及凭据边界

创建订单和支付准备不做自动重试。特别处理以下情况：

```swift
do {
    let prepared = try await service.prepareStart(
        options: options, modeID: selectedModeID, credential: credential
    )
    // 保存 prepared.trade.orderID，然后交给 App 的支付流程。
    _ = prepared
} catch let error as LaundryPaymentPreparationError {
    // 订单已经创建。先保存 error.binding（包含订单 ID 与支付方式）。
    // 按 underlyingError 处理登录失效或网络失败。
    // 用户决定继续时，只为已有订单调用：
    // service.preparePayment(binding: error.binding, credential: credential)
}
```

- `LaundryPaymentPreparationError` 保留已经创建的 `trade`、支付方式 `binding` 和后续预支付的 `underlyingError`。恢复时沿用该订单，不能直接重跑整个 `prepareStart`。
- 创建订单请求若超时、被取消、连接中断或响应无法解析，服务端仍可能已经建单。先用已有订单查询核对，再决定下一步；当前协议没有已确认的幂等键，库无法保证网络故障时“恰好创建一次”。
- 服务端业务码 `2` 映射为 `LaundryAuthError.loginRequired`，重新登录后继续处理已有订单。其他业务码通过 `LaundryQueryError.rejected(code)` 返回。
- `LaundryDeviceStartError` 区分二维码/图片错误、选项不匹配、支付方式不支持与支付响应不完整。不要把这些错误展示为设备启动成功。
- Token、二维码里的不透明设备码和支付参数都不应进入分析日志。凭据继续保存在钥匙串；支付参数应短暂使用，避免持久保存或上传。模型的普通字符串描述隐藏了二维码与支付参数，但显式读取属性仍需 App 自己保护。

## 5. WUSTLaundryDemo

Xcode 选择 `WUSTLaundryDemo` 后运行，或在包目录执行 `swift run WUSTLaundryDemo`。

1. 先通过菜单 `2` 登录并保存凭据。
2. 菜单 `4` → `1`，粘贴完整二维码文本或输入二维码图片路径。
3. Demo 查询并展示设备、门店、模式和标价。选择模式后，支付方式只有一种时自动绑定；有多种时输入编号选择。只有输入 `CREATE` 才会创建一笔真实订单并申请所选方式的预支付。
4. Demo 输出订单 ID、绑定文件 `binding-*.json` 和支付参数 `payment-*.json` 的路径。文件位于 `~/Library/Application Support/WUSTLaundryDemo/Payments/`，目录权限 `700`、文件权限 `600`，不导出 Token。参数交给宿主 App 对应支付方式的适配器，使用后删除。命令行 Demo 本身不包含支付 SDK。
5. 支付后在 Demo 输入 `1` 查询同一订单；重开 Demo 可在菜单 `4` → `3` 输入订单 ID 查询。预支付失败则走菜单 `4` → `2` 读取原来的绑定文件，沿用同一订单和方式，输入 `PREPAY` 才重新申请预支付。失败时也会输出绑定文件路径。

本次自动验证覆盖本地二维码图像识别、签名固定向量、模拟扫码/下单/预支付/订单查询、登录失效、模式校验、预支付失败恢复，服务端唯一方式自动绑定、多方式显式选择、绑定持久化后重试，以及创建订单超时后不自动重试。真实支付及设备运行仍需在明确选择设备和模式后进行现场验收。

## 协议来源

参考 [Night-stars-1/wash](https://github.com/Night-stars-1/wash)，核对版本固定为提交 `ffc25d25b980f8bef66b41d7d015936989ec825e`：

- [扫码读取 NQT](https://github.com/Night-stars-1/wash/blob/ffc25d25b980f8bef66b41d7d015936989ec825e/app/src/main/java/com/srap/wash/ui/scancode/ScanCodeScreen.kt)
- [HTTP 接口字段](https://github.com/Night-stars-1/wash/blob/ffc25d25b980f8bef66b41d7d015936989ec825e/app/src/main/java/com/srap/wash/logic/network/ApiService.kt)
- [请求签名](https://github.com/Night-stars-1/wash/blob/ffc25d25b980f8bef66b41d7d015936989ec825e/app/src/main/java/com/srap/wash/utils/SigningInterceptor.kt)
- [选择模式、下单与支付宝调用](https://github.com/Night-stars-1/wash/blob/ffc25d25b980f8bef66b41d7d015936989ec825e/app/src/main/java/com/srap/wash/ui/goodsdetail/GoodsDetailScreen.kt)

这里依据接口协议独立实现 Swift 代码，没有直接复制 Kotlin 实现。新增签名请求使用该版本观察到的 `android_app` / `1.60.3` 协议配置；这表示 HTTP 协议配置，不是将 Android 支付 SDK 搬到 Apple 平台。既有登录、空闲设备查询和订单查询继续沿用原请求配置。服务端变更仍需重新核对。
