# 沐浴热水后付费与一卡通

```swift
let service = ShowerPaymentService()
// 仅在设备 sync 已确认结束、amount > 0 且 identify 非空后调用：
let settlement = try await service.createSettlement(preOrderNo: identify, credential: credential)
if let orderID = settlement.orderID, !settlement.isPaid {
    let payment = try await service.prepareCampusCardPayment(orderID: orderID, credential: credential)
    // App 在 WKWebView 中加载 payment.cashierURL，用户通过官方收银台完成付款。
    // 返回 App 后，再调用 fetchPaymentStatus(orderID:credential:) 查询服务端订单。
}
```

## 注意事项

仅用于用水结束后的结算。正式订单号为空时继续查询原预生成号。已付款时不要再次准备支付。回跳后以订单详情为准，禁止记录收银台地址和凭据。
