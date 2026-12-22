# 希冀首页任务

## 原生独立账号登录

希冀使用独立凭据。即使账号看起来像学号，也不要从教务账号预填、锁定或复用密码。宿主自行控制展示和取消。

```swift
EducgNativeLoginView(snapshot: savedSnapshot) { client in
    self.client = client
    showingLogin = false
}
```

首次登录传入 nil。已有快照时，视图先尝试恢复会话。恢复成功直接回调，失效时显示登录表单，网络异常可重试。切换账号时重新创建视图并传入对应快照。

原生登录的 client.account 和快照 account 是用户填写的希冀账号。按该账号隔离 Keychain 和任务缓存。旧版快照和网页登录的 account 为 nil，应单独存放，不能自动归属当前教务账号。

## 希冀专用 CNN 验证码识别

每次登录重新读取官方表单。`EducgLogin.requiresCaptcha` 为真时获取同一会话的图片并要求验证码。仅在识别到已知的三字段学生表单时省略该字段。残缺或未知表单停止提交，登录后仍须验证首页。

获取图片后，`EducgNativeLoginView` 会在独立任务中调用 `EducgCaptchaRecognizer`，将 CNN 预测填入可编辑输入框，并保留原图供用户核对；不自动提交密码。模型或图片异常时保留当前挑战，让用户输入或换图。刷新创建新的 `EducgLogin`，验证码答案不能跨挑战复用。

```swift
let challenge = try await EducgLogin.prepare(account: account)
let result = try await Task.detached(priority: .userInitiated) {
    try EducgCaptchaRecognizer().recognize(imageData: challenge.captchaImage)
}.value
// 结果仅为预测。用户确认后，使用同一个 challenge 提交 result.code。
```

### 模型与预处理

模型随 Swift Package 以完整资源包 `Educg/Resources/EducgCaptcha.mlpackage` 打包，不依赖开发机器的 CNN 目录。保留提供的模型原始内容，第一次需要时编译并加载，在进程中缓存并串行复用。SwiftPM 当前对 `.process` 会递归处理 mlpackage 内部模型、漏传权重依赖，因此这里使用 `.copy`，由 Core ML 运行时完整编译资源包；无需 App 修改构建安全设置或添加编译脚本。

当前使用 R2 模型。原始图片必须为 130×48；调用端解码为 sRGB，将 RGB 通道转换为 Float32 `[1,3,48,130]`（NCHW），并执行一次 `(255 - pixel) / 255`。R2 不内置这一步归一化，不做二值化、分色或放大；尺寸不符直接报错。输出为 `logits [1,5,31]`，按内嵌 alphabet `23456789abcdefghjkmnpqrstuvwxyz` 从左到右逐位 argmax，返回五位小写字符。字符表与输入输出形状在加载时校验，非有限输出拒绝返回。

CNN 默认允许 Core ML 选择计算单元；运行时预测错误会用缓存的 CPU 模型重试一次。不据此推断使用 Neural Engine，也不把 logits 或 softmax 当成正确概率。模型不带经过校准的放弃阈值，因此当前接口不以“三票”或置信度声称预测可靠。旧 Vision 投票、颜色后备及 `agreeingVariants` 已移除，学校与智慧树算法不受影响。

### 模型来源与验证

当前模型来自用户提供的 `CNN/outputs/coreml-r2/EducgCaptchaR2.mlpackage`，在库内保留资源名 `EducgCaptcha.mlpackage`。预处理参照 `tools/export_verify_r2.py`。Checkpoint SHA-256：`4968a51cd42b5840f91eefe999002aeffcc0a9a1da9d33124027e24499a21de2`。这里只接入已训练模型，没有重训或调参。来源 verification.json 报告 CPU/ALL 在 500 张留出集上均为 500/500；这不等于实时登录成功率。

自包含测试使用模型项目测试集的 `0000.png`（标签 `hbnsy`）作为公开验证码夹具，核对模型资源打包、RGB 输入和内嵌归一化，另测解码顺序、形状、非有限数及错误图片尺寸。旧模型项目原报告为 297/300，不代表当前 R2 的实时登录通过率。

### R2 接入验证（2026-12-17）

使用当前 Swift 识别器源码和实际打包资源，对 `dataset/3500/test` 的 500 张图片推理，结果与标签一致 500/500；10 项 Educg 相关测试通过。模型资源与提供的 R2 文件逐文件哈希一致。本次没有提交账号密码，没有验证完整登录或真机表现。

### 初版模型历史验证（2026-12-16，非当前 R2）

使用 WF 的 `EducgCaptchaRecognizer` 源码及实际打包资源，对模型项目测试集 300 张重新推理：297 张与标签一致（99%），300 张均与原 Core ML 参考预测一致，运行异常为 0。这个集合已有训练项目测试报告，结果表示模型移植一致性，不是新的独立准确率估计。

本机这次端到端调用首张约 138 毫秒，后续中位约 9 毫秒，包含图片读取、解码及特征输入；没有使用优化编译，不能与模型项目只测预测调用的计时直接对比，也不代表 iPhone/iPad 性能。

另从希冀匿名获取 20 张全新图片，最终目视核对 20/20 一致，未提交账号、密码或验证码给登录接口。初次小图标注有四个字符被读错，放大复核后修正，因此标签仍存在人工辨读局限。这只是小样本结果，不能视为稳定 100% 或完整登录成功率。

macOS 自包含测试覆盖真实模型打包与参考图、模型缓存并发调用、逐位解码、无效输出、错误尺寸与损坏图片；iOS 15 模拟器完整库构建通过。尚未进行 iPhone/iPad 真机推理或真实账号登录验收。

### 旧 Vision 试验记录

替换前的五版本 Vision 加颜色后备，在一批 8 张目视核对中正确 7 张；追加 20 张时重跑后正确 11、错误 2、放弃 7（有效识别率 55%），且曾出现全部请求执行错误。此前小样本上的 87.5% 并不稳定。这些记录属于已移除的旧方案，不能用于评价当前 CNN。两类方案均未通过提交密码来验证验证码答案，识别准确率与完整账号登录成功率需分别统计。

## 官方网页登录备选

在 SwiftUI 中展示 `EducgLoginView`。登录成功后 WF 会在独立临时会话里验证学生首页，宿主负责关闭登录界面并保留 client。

```swift
EducgLoginView { result in
    switch result {
    case .success(let client):
        self.client = client
        showingLogin = false
    case .failure(let error):
        message = error.localizedDescription
    }
}
```

## 首页任务与恢复

```swift
let tasks = try await client.fetchCourseTasks()
let snapshot = client.sessionSnapshot()
```

每次刷新先读取当前会话的 `https://course.educg.net/main.jsp`，再并发读取首页启用的已知任务区域（包括 `assignment/mainActiveAssigns.jsp`）。将首页和各区域的卡片按任务 ID 去重。任一区域请求或解析失败时抛出错误，宿主应保留上一次成功的结果。不切换课程，不跟随卡片进入作业或考试。保留首页尚未截止的任务，包含尚未开始的任务。首页没有提交状态，不能将这些任务统一标成未提交。空列表只表示首页没有识别到有效任务。

`EducgTask` 提供 id、kind、category（网页类别原文）、title、startTime、deadline。日期按北京时间解析，建议展示时指定 Asia/Shanghai。结果按截止时间、标题自然顺序、id 排列。当前已观察到作业卡片，其他类别仅支持相同布局及起止时间格式。

快照含登录凭据，只能由宿主按账号隔离存入本机 Keychain，不记录或同步。调用 `try await EducgClient.restoreSession(snapshot)` 验证会话。返回 nil 或刷新抛出 `EducgError.loginRequired` 时重新展示登录页。网络或页面异常时保留快照和已有缓存。退出时释放 client 并删除快照。
