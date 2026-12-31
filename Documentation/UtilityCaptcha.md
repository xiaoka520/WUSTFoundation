# 图形验证码识别

`UtilityCaptchaRecognizer().recognize(imageData:)` 异步返回五位 ASCII 数字，图像处理与 Vision 在后台执行。适用于当前 120×40 RGB 图片；不接受其他尺寸，也不加载希冀或一卡通模型。

识别失败时保留原图供手动输入。刷新图片后丢弃旧结果，发送短信和提交登录需由用户确认。
