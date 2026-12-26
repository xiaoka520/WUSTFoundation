# 一卡通与宿舍电费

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

宿主需要记住密码时，可使用 `CampusCardNativeLoginView(account:onAuthenticated:content:)`。登录成功后回调提供客户端及本次提交的账号、密码。仅在用户启用后存到本机钥匙串，退出时清除。仅在没有可用令牌时使用新 challenge 的 `login(account:password:)`，由宿主合并并限制重试。不要记录凭据或请求正文。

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

`choice` 须来自当前客户端，已选到包含房间的末级。WF 使用服务端返回的各级标识和名称，向 `utilities/bind` 提交一次，随后从 `utilities/config` 回读并逐项核对七个定位标识。成功只代表回读时学校默认地址与所选地址相符。需要显示电量时再单独查询。

同一账号请串行提交，避免多次点击并发覆盖。不要将写入放入自动重试流程。遇到 `CampusCardError.bindingUnconfirmed` 或请求中途被取消时，学校可能已保存修改，先调用 `electricity()` 查看当前默认电表。登录会话更换后需用新客户端重新获取选项。

## 协议与实现

全部请求通过 URLSession 发往学校一卡通 HTTPS 服务。登录时按 PC 端协议获取公钥上下文，以 SM4 解开平台包装，使用 SM2 C1C3C2 加密师生表单，提交 id 和 params。SM2、SM3、SM4 均由 Swift 实现，随机数使用系统 SecRandomCopyBytes。不加载脚本或网页，不执行自动刷新或绑卡。实现限用于一卡通互操作，未经过独立安全审计。
