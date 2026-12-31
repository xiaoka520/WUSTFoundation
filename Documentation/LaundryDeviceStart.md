# 扫码设备、选择模式与支付启动

## 读取二维码并展示设备

```swift
import WUSTFoundation

let service = LaundryDeviceStartService()

// scanText 来自相机扫码回调。
let code = try LaundryQRCode(scannedText: scanText)
let options = try await service.fetchOptions(qrCode: code, credential: credential)

// 展示 options.device.name、organizationName 和 options.modes，供用户选择。
// 每个 mode 包含 skuID、name、feature、price、discountPrice、unit 等信息。
```

```swift
let code = try LaundryQRCodeReader().read(imageData: imageData)
let options = try await service.fetchOptions(qrCode: code, credential: credential)
```

## 用户选择后创建订单、获取支付参数

```swift
// selectedModeID 必须来自刚才 options.modes 中用户选中的 skuID。
let prepared = try await service.prepareStart(
    options: options,
    modeID: selectedModeID,
    credential: credential
)

// 立即保存 orderID，后续支付和订单查询都继续使用这一笔订单。
let orderID = prepared.trade.orderID
let paymentParameters = prepared.payment.prepayParameters
// 将 prepared.binding 编码保存，与订单一起恢复支付方式。
let bindingData = try JSONEncoder().encode(prepared.binding)
```

## App 承担支付 UI 与回调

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

## 失败恢复及凭据边界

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

## 注意事项

由用户核对设备、模式和金额后确认下单。超时或取消后先查原订单，避免重复创建或扣款。支付回调后重新查询订单，支付成功和设备运行分别确认。不要记录支付参数。
