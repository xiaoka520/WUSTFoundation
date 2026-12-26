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

客户端仅在内存中使用。电费和卡余额复用同一客户端。退出或切换账号时丢弃客户端及旧结果，取消进行中的请求。仅在 `CampusCardError.loginRequired` 时提示重新登录一校通，不触发学校 CAS。不保存或记录密码、验证码、令牌或请求正文。

## 协议与依赖

全部请求通过 URLSession 发往学校一校通 HTTPS 服务。登录时按 PC 端协议获取公钥上下文，以 SM2 C1C3C2 封装师生表单，提交 id 和 params。JSCore 仅执行本地加密库，使用 SecRandomCopyBytes 提供随机数。没有网页、远程脚本、自动刷新或绑卡操作。

CampusCrypto.js 包含 MIT 许可及以下依赖。需要重新生成时，在空目录中安装依赖，保存下方入口为 crypto-entry.js，构建后将许可证和版本头保留在生成文件前。

```sh
npm install --ignore-scripts sm-crypto-v2@2.0.2 @noble/ciphers@1.3.0 @noble/curves@1.9.8 @noble/hashes@1.8.2 esbuild@0.25.12
node_modules/.bin/esbuild crypto-entry.js --bundle --global-name=CardCrypto --outfile=CampusCrypto.js
```

```js
import {sm2, sm4} from 'sm-crypto-v2'
export function unwrap(bytes) {
  return sm4.decrypt(bytes, Array.from('w687-9+3C_H&je_5', c => c.charCodeAt(0)), {output:'array'})
}
export function seal(bytes, key) {
  if (!sm2.verifyPublicKey(key)) throw Error('invalid key')
  return sm2.doEncrypt(bytes, key, 1)
}
```
