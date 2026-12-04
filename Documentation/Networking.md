# 内部请求层

本轮保持公开 API 不变，不新增依赖或网络 Actor。实际账号的 URLSession（含 Cookie jar、代理、IPv4 策略和生命周期）仍由现有调用方管理。

```
业务服务（路径、参数、业务码、原有公开错误）
  → TeachingPageLoader（教务 HTML 认证及最终 URL 校验，仅教务）
  → HTTPTransport（URLSession、取消、响应字节限制、明确允许的网络重试）
```

`SiteConfiguration` 仅描述请求头、缓存、超时、文本编码和 Cookie 使用策略，不保存 Cookie 或凭据。Cookie Header 可以由业务传入；自动 Cookie 仍来自对应账号的 session。站点原有 UA、Referer、表单编码和 Cookie 取值规则保留，不全局强加浏览器身份。

## 校验与重放

- `HTTPTransport.send` 返回 `HTTPResponse`。业务可通过 `validate(statuses:redirect:requestedURL:)` 声明允许的 HTTP 状态范围和最终 URL 规则，也可先执行其特有的认证判断。HTTP 401、跳转登录页和 HTML 内认证跳转的判断顺序由业务保留。
- `HTTPRedirectPolicy.reject` 通过 task delegate 阻止跟随重定向；`sameOrigin` / `sameResource` 在 session 跟随后校验最终 URL，与旧教务加载器一致，不是跨域凭据转发防护。自定义 session delegate 行为仍由调用方决定。
- `RequestReplayPolicy.never` 为默认值。只有业务声明 `.readOnly` 时，超时或连接中断可等待 150ms 后重试一次，不按 GET/POST 推断业务语义。HTTP 错误、业务拒绝、证书错误及取消不重试。
- 传输层不负责 CAS、重新登录、认证恢复后的重放或用户验证。原有 WUSTLoginClient 协调逻辑保持原样，不叠加新的认证重试循环。
- 密码提交、验证码发送、密钥登记/删除、支付、下单和设备启动未迁入自动重试路径。
- `maximumResponseBytes` 是 URLSession 完成缓冲后、业务解析前的限制，不是流式内存上限。教务 HTML 限制为 8MiB；通知 PDF 保留调用方指定限制和原有公开错误。其他服务不擅自新增响应上限。
- HTTPError 仅在内部使用；业务适配器将其转换为原有公开错误，网络与取消错误原样传递。

## 当前迁移范围

课表（含校历）、成绩、考试共用 TeachingPageLoader；这些服务的请求构造共用教务 SiteConfiguration。图书馆只读页、通知 HTML/PDF、学生信息使用 HTTPTransport，保留各站点专有验证与编码。物联网、登录协议、通行密钥和头像的专用重定向协议保持原样；后续逐业务迁移，不一次替换所有 session.data 调用。

## 验证

HTTPTransportTests 使用合成 URLProtocol 验证默认禁止重放、只读 POST 重试及次数上限、取消时不发送、503 不自动重放、状态和 URL 策略、响应字节限制、站点配置不共享 Cookie。现有业务回归继续验证解析、认证跳转和错误类型。测试不代表真实学校服务已实测。
