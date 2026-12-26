# 一卡通 CNN 验证码

使用用户提供的 `CNN-Mac-Four-3500.zip` 中 `four_contrast_run/final.pt`，不是希冀的五字符模型。运行 `Scripts/export_campus_card_captcha.py` 转成 FP32 Core ML，最低转换目标 iOS 15；没有重训或调参。模型随库以 `CampusCard/Resources/CampusCardCaptcha.mlpackage` 完整复制，首次需要时编译，进程内缓存并串行复用。默认允许 Core ML 选择计算单元，预测执行错误时用 CPU 重试一次；这不证明实际使用了 Neural Engine。

原权重 SHA-256：`0aa4edaafbfafcb1e46bd3827f5b8fd1e38e5eff380e7c3d3a7046594e1d01ca`。输入 `pixels` 为 Float32 `[1,3,40,120]`，输出 `logits` 为 `[1,4,33]`；字符顺序 `23456789abcdefghijklmnpqrstuvwxyz`。训练标签将 0/o/O 归到 q，调用端按原字符表输出，不自行改写字符。

预处理必须使用原始 120×40 RGB 图片：在单张图片内按完整 RGB 三元组计数。颜色出现至少 26 次且不是纯白时，各通道转换为 `0.55 + 0.45 * (255 - pixel) / 255`，其他像素为 0；再按 NCHW 排列。不叠加反色、二值化、灰度化、缩放或额外归一化。尺寸错误、损坏图片和非法模型输出会报错。识别结果是预测，未设经过校准的置信度阈值。

## 接入

原生 `CampusCardNativeLoginView` 获取验证码后在后台识别并自动填入，保留原图、编辑和刷新功能。模型失败时保留同一挑战供人工输入。填写完成后仍需主动点击登录，不自动提交密码。

服务调用支持不填写验证码的重载：

```swift
let challenge = try await CampusCardLogin.challenge()
let client = try await challenge.login(account: account, password: campusCardPassword)
```

它只识别当前挑战，并执行一次原有的一卡通密码登录，不循环提交、不使用学校 CAS。已有一卡通会话由宿主优先恢复；本接口不会自行续登或更新 token。原先显式传入 `captcha:` 的方法仍可使用。

仅识别、不提交凭据：

```swift
let code = try await challenge.recognizedCaptcha()
```

同步识别器 `CampusCardCaptchaRecognizer().recognize(imageData:)` 应在主线程之外调用。所有调用均只使用本机模型，不上传图片。

## 验证范围

- 用提供的原图及 SHA-256 清单核对 499 张测试图片。转换后 Core ML 的 499 个预测均与原 GPU 和本机 PyTorch CPU 一致，最大 logit 绝对误差约 `9.06e-6`。
- 使用库内实际 Swift 解码、颜色频次预处理和打包模型再次推理，499/499 与 Python Core ML 参考预测一致。
- 按提供的 reviewed_v3 标签，498 张有标签的图片中正确 497 张。标签大部分来自模型标注，只有部分人工复核；该结果不是新的独立盲测或实时登录成功率。
- 实时匿名获取的一卡通图片确为 120×40 RGB，识别为 `qcts`，与图片目视相符。没有提交账号、密码或验证码，也没有验证服务端接受情况。
- 三项针对性测试覆盖真实模型参考图与缓存复用、完整 RGB 计数/25 与 26 边界/纯白剔除、四位解码与非法输出。

尚未验证 iPhone/iPad 真机推理和真实账号完整登录。原图测试集、PyTorch 权重和临时匿名挑战不随库分发；只保留一张不含凭据的匿名测试夹具。

## 导出复现

解压提供的模型包后，在安装有 PyTorch、coremltools、NumPy 的环境运行：

```sh
python Scripts/export_campus_card_captcha.py /path/to/CNN-Four-3500 /path/to/CampusCardCaptcha.mlpackage
```

脚本校验权重摘要和训练配置，使用 `weights_only=True` 读取检查点，并拒绝覆盖已有输出。本次环境为 torch 2.7.1、coremltools 8.3.0、NumPy 1.26.4；此组合虽有版本兼容提示，已完成上述实际转换及数值核对。
