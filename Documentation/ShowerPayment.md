# 沐浴热水后付费与一卡通

此接口只接续热水器使用后的结算；不会解锁、出水或远程结束设备。支付渠道固定为 `1501` 一卡通，独立于通用洗衣设备的可选支付渠道；不根据设备的通用 payTypes 数组排除校园支付。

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

`orderID == nil` 表示正式订单尚未生成；App 可稍后对同一预生成号查询创建结果，不要另造单号。不轮询到无穷、不自动启动收银台。若已付款，不要再次获取支付参数。支付准备失败时保留正式 orderID，只重试 prepareCampusCardPayment，不能重启设备或重复生成交易。收银台取消/失败后可通过同一 orderID 恢复。

请求按当前官方公开 `pay_addOrder.770fc684.js` 核对：`order/afterPay/creating` 的请求体是 `orderNo=<预生成号>`。研究文档所述 tradeType/orderType/afterPayPreOrder 属于路由/跳转层，不能原样作为此 API 参数。正式订单号随后用于 `pay/unify/prePay` 的 orderNo，payType 固定 1501。

收银台支持服务端 prepayParam 为 JSON 参数对象或胖乖 HTTPS URL（包括 hash 中的参数）；必须有 vcode、txamt、journo、payResultUrl，金额沿用服务端，完整保留 page/query/aliuserid。库只构造官方 H5 收银台地址，不直接扣款，不把回跳 SUCCESS 当支付成功；最终以 order/detail 状态为准。未知返回结构直接报错，不猜测商户参数或支付流水。

真实历史订单的 payType 1501 来自用户提供的研究；这不能证明本 SDK 新支付已经成功。本次未使用真实 token、未启动设备、未创建真实订单、未试扣款。请求编排和参数解析使用合成响应验证，真实 1501 预支付返回结构、WKWebView/17wanxiao SDK 与实际一卡通扣款仍待验收。不要记录或持久化 cashierURL、vcode、支付参数和登录 token。
