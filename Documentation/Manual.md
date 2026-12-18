# WUSTFoundation 开发者接入指南

`WUSTFoundation` 是一个专为 Apple 平台（iOS 15+、macOS 15+、visionOS 1+）设计的 Swift Package，封装了武汉科技大学（WUST）校园信息化系统及周边生活服务（如胖乖生活洗衣机）的网络请求、认证流程与数据解析。

本文档面向下游应用开发者，旨在帮助你快速理解 SDK 架构，并顺畅地接入各项校园业务能力。

---

## 目录

1. [快速上手（Quick Start）](#1-快速上手quick-start)
2. [环境要求与集成配置](#2-环境要求与集成配置)
3. [核心架构与设计思想](#3-核心架构与设计思想)
4. [统一身份认证与会话管理](#4-统一身份认证与会话管理)
   - 4.1 [初始化 Client](#41-初始化-client)
   - 4.2 [原生账号密码登录（内置滑块）](#42-原生账号密码登录内置滑块)
   - 4.3 [短信验证码登录](#43-短信验证码登录)
   - 4.4 [WKWebView 网页托管登录](#44-wkwebview-网页托管登录)
   - 4.5 [会话检查、保活与退出](#45-会话检查保活与退出)
5. [教务业务功能接入](#5-教务业务功能接入)
   - 5.1 [学生基本信息](#51-学生基本信息)
   - 5.2 [学期、课表与教学周历](#52-学期课表与教学周历)
   - 5.3 [课程成绩查询](#53-课程成绩查询)
   - 5.4 [考试安排查询](#54-考试安排查询)
   - 5.5 [学分完成情况](#55-学分完成情况)
   - 5.6 [培养方案](#56-培养方案)
6. [校园公共服务（免登录 / 独立服务）](#6-校园公共服务免登录--独立服务)
   - 6.1 [学校通知资讯与 PDF 附件](#61-学校通知资讯与-pdf-附件)
   - 6.2 [图书馆服务](#62-图书馆服务)
   - 6.3 [第二课堂成绩单](#63-第二课堂成绩单)
   - 6.4 [校车时刻表](#64-校车时刻表)
7. [胖乖生活物联网（洗衣机）](#7-胖乖生活物联网洗衣机)
   - 7.1 [独立身份认证](#71-独立身份认证)
   - 7.2 [门店与空闲设备查询](#72-门店与空闲设备查询)
   - 7.3 [使用中订单与实时倒计时](#73-使用中订单与实时倒计时)
8. [错误处理与接入最佳实践](#8-错误处理与接入最佳实践)
9. [核心 API 与模型速查表](#9-核心-api-与模型速查表)

---

## 1. 快速上手（Quick Start）

通过以下几行代码，即可实现登录学校教务并获取当前学期课表：

```swift
import Foundation
import WUSTFoundation

// 1. 初始化 Client（建议保存在账号管理单例或 ViewModel 中）
let client = try WUSTLoginClient(username: "你的学号")

// 2. 原生账号密码登录（SDK 内部自动处理滑块拼图验证）
let loginResult = try await client.loginWithAuthServer(password: "你的教务密码")

guard case .authenticated = loginResult else {
    print("登录未完成，需重新登录")
    return
}

// 3. 查询当前学期课表
let termList = try await client.fetchAcademicTerms()
if let currentTerm = termList.terms.first(where: { $0.id == termList.selectedTermID }) {
    let timetable = try await client.fetchTimetable(term: currentTerm)
    print("获取到课程数量：\(timetable.meetings.count)")
}
```

---

## 2. 环境要求与集成配置

### 2.1 运行与编译环境
- **Swift 工具链**：Swift 6.4+（支持 Swift 6 严格并发模式）
- **支持平台**：
  - iOS 15.0+
  - macOS 15.0+
  - visionOS 1.0+
- **第三方依赖**：`SwiftSoup`（HTML DOM 解析，锁定版本 >= 2.14.3）
- **系统 Framework**：Foundation、URLSession、Network（教务 IPv4 连接）、Vision（用于 OCR 图像处理）、WebKit（可选导入，用于托管网页登录）

### 2.2 在 Xcode 中添加依赖
1. 打开 Xcode 项目，点击菜单 **File** -> **Add Package Dependencies...**
2. 输入仓库地址：`https://github.com/xiaoka520/WUSTFoundation.git`
3. 选择对应的分支（如 `main`）或指定版本。
4. 在 App Target 的 **Frameworks, Libraries, and Embedded Content** 中添加 `WUSTFoundation`。

### 2.3 Package.swift 集成方式
若在其它 Swift Package 中引入，请在 `Package.swift` 中配置：
```swift
dependencies: [
    .package(url: "https://github.com/xiaoka520/WUSTFoundation.git", branch: "main")
],
targets: [
    .target(
        name: "YourAppTarget",
        dependencies: [
            .product(name: "WUSTFoundation", package: "WUSTFoundation")
        ]
    )
]
```

---

## 3. 核心架构与设计思想

`WUSTFoundation` 采用现代化 Swift 并发架构与分层设计：

```mermaid
flowchart TB
    subgraph UI ["业务层 (宿主 App)"]
        AppUI[SwiftUI / UIKit 界面]
        AppStorage[凭据与课表本地持久化]
    end

    subgraph Entry ["统一入口 (Actor)"]
        Client[WUSTLoginClient<br/>线程安全会话协调器]
    end

    subgraph CoreServices ["业务 Service 层"]
        AuthServer[AuthServerLoginService / SMS]
        Undergrad[教务系统业务: 课表 / 成绩 / 考试 / 学籍]
        NoticeSvc[NoticeService<br/>学校公开通知 / PDF]
        LaundrySvc[胖乖洗衣业务: 设备 / 订单 / 轮询 Monitor]
        ExtraSvc[图书馆 / 第二课堂 / 校车]
    end

    subgraph Infrastructure ["基础支撑层"]
        Net[URLSession 隔离容器]
        Captcha[AuthServerCaptchaService<br/>滑块检测与轨迹合成]
        Parsers[SwiftSoup DOM & JSON 解析器]
    end

    AppUI --> Client
    AppUI --> NoticeSvc
    AppUI --> LaundrySvc
    Client --> AuthServer
    Client --> Undergrad
    Client --> ExtraSvc
    AuthServer --> Captcha
    Undergrad --> Parsers
    NoticeSvc --> Parsers
    LaundrySvc --> Net
    Undergrad --> Net
```

### 关键设计原则：
1. **基于 Actor 的线程安全保障**：`WUSTLoginClient` 与 `LaundryOrderMonitor` 被声明为 `actor`，天然防止会话竞争、多线程重入及状态错乱。
2. **会话容器隔离**：默认使用 `.ephemeral` 独立 CookieJar，不同 `WUSTLoginClient` 实例之间会话完全隔离，切换账号无污染风险。
3. **分层分治，各司其职**：
   - **高层编排（Client）**：适合业务层直接调用，一条龙完成认证、Cookie 管理与数据解析。
   - **中层网络（Service）**：接收已认证的 `session` 或 `cookie` 发送具体网络请求。
   - **底层纯解析（Parser）**：无网络副作用，接收 HTML/JSON 返回结构化强类型 Model，易于离线单测。
4. **服务边界分明**：
   - **教务系统**：由 `WUSTLoginClient` 统一托管账号登录和教务会话。
   - **学校通知**：完全公开免登录，直接使用 `NoticeService` 即可。
   - **胖乖洗衣**：第三方商业系统，通过独立手机号和 Token 鉴权，不与教务混用。

---

## 4. 统一身份认证与会话管理

学校认证系统采用统一身份认证中心（`/authserver/login`），后端具有滑块验证码风控保护。

### 4.1 初始化 Client

每个登录账号应对应一个 `WUSTLoginClient` 实例：

```swift
// username 为官网支持的登录账号，可填写学号或手机号
let client = try WUSTLoginClient(username: "202100010001")
```

Client 默认使用 IPv4，覆盖其原生登录和业务会话。如需允许系统选用 IPv6：

```swift
let client = try WUSTLoginClient(username: "202100010001", allowsIPv6: true)
```

`true` 表示恢复系统双栈选路。底层 Service 使用调用者传入的 URLSession、独立洗衣机会话及 WKWebView 不受此参数控制。IPv4 模式使用包内回环 CONNECT 转发，端到端 TLS/Cookie 仍由 URLSession 处理；macOS App Sandbox 需允许网络客户端及服务器（回环监听）。自定义会话代理冲突会抛出 `WUSTNetworkError`，详见 [登录配置](Login.md#默认-ipv4-与-ipv6-开关)。

> **注意**：请在全局状态（如 `AppEnvironment` 或 `AccountManager`）中持有该 client 实例，后续所有教务请求均复用它，**切勿每次请求都重新实例化**。

---

### 4.2 原生账号密码登录（内置滑块）

SDK 内部集成了新版滑块自动识别、仿生轨迹算法及参数加密，开发者无需自己写滑块交互：

```swift
do {
    let result = try await client.loginWithAuthServer(
        password: "user_password",
        maxSliderAttempts: 3 // 滑块重试次数上限（1-5，默认 3）
    ) { diagnostic in
        // 可选：接收滑块诊断回调，可用于调试或埋点
        if case .result(let code) = diagnostic {
            print("滑块校验服务端返回码：\(code)")
        }
    }

    switch result {
    case .authenticated(let cookie):
        print("登录成功，当前已建立教务会话")
    case .loginRequired:
        print("登录未完成，请检查账号密码")
    }
} catch {
    print("登录过程异常：\(error)")
}
```

**认证逻辑闭环说明**：
1. SDK 访问 `/authserver/login` 获取动态表单隐藏字段（如 `execution`、盐值）。
2. 请求滑块挑战，本地执行像素对齐与仿生轨迹生成（1.4s 拟人曲线）。
3. 校验通过后提交加密凭据，并顺延跟进重定向。
4. 检查教务会话并读取学生信息页面，确认页面可访问和解析后返回登录成功。学生身份以学校返回的数据为准。

---

### 4.3 短信验证码登录

当账号开启短信两步验证，或通过手机动态码登录时使用：

```swift
// 第一步：发送验证码（支持传学号或绑定手机号，SDK 自动完成滑块并调用接口）
let cooldownSeconds = try await client.sendLoginSMSCode(to: "13800000000")
print("验证码已发送，重发冷却时间：\(cooldownSeconds ?? 60) 秒")

// 第二步：用户输入短信验证码后提交登录
let result = try await client.loginWithSMSCode("123456")
if case .authenticated = result {
    print("短信登录成功！")
}
```

---

### 4.4 WKWebView 网页托管登录

若用户遇到极端人机验证或需要走官方 Web 登录，可直接在 App 内嵌入 `WKWebView`：

```swift
#if canImport(WebKit)
import WebKit

@MainActor
func setupWebView(client: WUSTLoginClient) -> WKWebView {
    let webView = UndergraduateWebLogin.makeWebView()
    // 加载官方统一认证教务重定向入口
    webView.load(URLRequest(url: UndergraduateWebLogin.entryURL))
    return webView
}

@MainActor
func onUserFinishedLoginInWebView(webView: WKWebView, client: WUSTLoginClient) async throws {
    // 当检测到重定向至教务站点后，一键提取 Cookie 并注入 client
    let result = try await UndergraduateWebLogin.complete(in: webView, using: client)
    if case .authenticated = result {
        print("网页登录提取成功，教务会话已就绪！")
    }
}
#endif
```

---

### 4.5 会话检查、保活与退出

```swift
// 1. 检查当前会话是否依旧有效（多用于 App 启动冷启动或进入前台时）
let sessionState = try await client.ensureSession()
if case .loginRequired = sessionState {
    // 会话已过期，需要重新展示登录界面
}

// 2. 安全登出
await client.logout() // 取消进行中请求、清理 Cookie 容器、重置凭据
```

---

## 5. 教务业务功能接入

所有教务接口均作为 `WUSTLoginClient` 的异步扩展方法提供，统一由 client actor 调度并发。

### 5.1 学生基本信息

```swift
let student: StudentInfo = try await client.fetchStudentInfo()

print("姓名：\(student.name)")
print("学号：\(student.studentID)")
print("学院：\(student.college)")
print("专业：\(student.major)")
print("班级：\(student.className)")
print("身份证号：\(student.idNumber)")
```

头像来自统一认证个人中心，通过以下接口按需读取：

```swift
let imageData: Data? = try await client.fetchStudentAvatar()
let studentWithAvatar = try await client.fetchStudentInfo(includeAvatar: true)
let avatarData = studentWithAvatar.avatarData
```

返回的是原始图片字节，可传给 UIImage 或 NSImage。学校未设置头像时返回 nil。原有无参数的 `fetchStudentInfo()` 只读学籍信息，其 `avatarData` 为 nil；传入 `includeAvatar: true` 时，头像请求失败会抛错。需要分别处理资料和头像的加载状态时，分别调用两个接口。

登录成功后 client 在内存中保留统一认证与教务 Cookie，个人中心接口自行建立所需页面会话。个人中心要求重新认证时抛 `StudentAvatarError.authenticationRequired`，可重新完成登录。App 管理图片缓存和显示。低层 `StudentAvatarService().fetchAvatar(using: session)` 可使用调用方已有的统一认证会话。Demo 登录后选菜单 15，可检查图片字节数。

---

### 5.2 学期、课表与教学周历

课表模块采用两阶段模型：**获取学期列表** -> **指定学期抓取课表与校准周历**。

`client.fetchAcademicTerms()` 使用学生信息中真实学号的前四位作为入学年份，过滤起始年份早于入学年份的学期。例如学号以 `2026` 开头时，返回列表保留 `2026-2027-1`、`2026-2027-2` 及之后的学期，排除 `2025-2026-1` 等更早学期。手机号登录同样适用。被过滤的默认选中学期会变为 nil，列表也可能为空。学号或学期 ID 无法识别年份时保留对应原始数据。直接调用低层 `TimetableService.fetchAcademicTerms(cookie:studentID:using:)` 时，传入学号即可启用相同过滤。

```swift
// 1. 获取所有可选学期
let termOptions = try await client.fetchAcademicTerms()
guard let currentTerm = termOptions.terms.first(where: { $0.id == termOptions.selectedTermID }) else {
    return
}

// 2. 拉取整学期课表（返回去重后的完整课程节次模型）
let timetable = try await client.fetchTimetable(term: currentTerm)

// 3. 按周次或星期进行本地高效筛选（无额外网络请求）
let week3MondayCourses = timetable.meetings(inWeek: 3, on: .monday)
for course in week3MondayCourses {
    print("\(course.name) | 教室：\(course.location ?? "未知") | 节次：\(course.sections)")
}

// 4. 校准教学周与公历日期对应关系
let calendar = try await client.fetchTeachingCalendar()
let currentWeekRange = try calendar.range(ofWeek: calendar.referenceWeek)
print("当前第 \(calendar.referenceWeek) 周，公历区间：\(currentWeekRange.startDate.yyyyMMdd) ~ \(currentWeekRange.endDate.yyyyMMdd)")
```

> **教学周换算提示**：
> `TeachingCalendar` 会向教务发送一次时间锚点校准。校准完成后，所有关于周次、星期与具体公历日期的推算均在本地完成，无需重复请求网络。

---

### 5.3 课程成绩查询

```swift
// 1. 获取可选筛选条件（所有学期、课程性质如必修/选修、显示方式等）
let options = try await client.fetchGradeQueryOptions()

// 2. 构造查询条件（默认 GradeQuery() 查询所有历史成绩）
let query = GradeQuery(
    termID: currentTerm.id, // 传 nil 表示查询全部学期
    displayMode: .best      // .best 表示最好成绩；.all 表示全部记录
)
let report: GradeReport = try await client.fetchGrades(query: query)

for record in report.records {
    print("""
    课程：\(record.courseName)
    学分：\(record.credits ?? "-")
    成绩：\(record.score)
    绩点：\(record.gradePoint ?? "-")
    性质：\(record.courseNature ?? "-")
    """)
}
```

---

### 5.4 考试安排查询

```swift
// 1. 获取考试查询条件
let options = try await client.fetchExamQueryOptions()

// 2. 指定学期查询考试
let schedule = try await client.fetchExamSchedule(
    query: ExamQuery(termID: options.selectedTermID ?? "")
)

// schedule.arrangements 包含了集中排考与自排考的合并列表
for exam in schedule.arrangements {
    print("""
    考试科目：\(exam.courseName)
    时间：\(exam.timeText ?? "待定")
    考场：\(exam.location ?? "待定")
    座位号：\(exam.seatNumber ?? "-")
    """)
}
```

---

### 5.5 学分完成情况

提供毕业审查学分进度、通识必修/选修修读状态、不及格课程及各门课程详细进度：

```swift
let progress: CreditProgress = try await client.fetchCreditProgress()

// 课程分类和通选课默认过滤要求学分与已获学分均为 0 的分类；需要全部分类时：
// let progress = try await client.fetchCreditProgress(includeAllGeneralElectives: true, includeAllCourseCategories: true)

// 查看各大类课程要求与已获得学分
for category in progress.courseCategories {
    print("分类：\(category.name)，要求：\(category.requiredCredits ?? 0)，已获：\(category.earnedCredits ?? 0)，剩余：\(category.remainingCredits ?? 0)")
}

// 历史学期修读统计
if let stats = progress.pastSemesterStatistics {
    print("已修课程门数：\(stats.completedCourseCount ?? 0)，不及格课程：\(stats.failedCourseCount ?? 0)")
}
```

---

### 5.6 培养方案

支持读取全篇培养方案文字正文及结构化的合并单元格表格（保留了 `rowSpan` 和 `columnSpan` 拓扑信息）：

```swift
let plan = try await client.fetchTrainingPlan()
print("方案名称：\(plan.title)")

for block in plan.blocks {
    switch block {
    case .paragraph(let text):
        print("正文段落：\(text)")
    case .table(let table):
        print("表格：\(table.rowCount) 行 x \(table.columnCount) 列")
        // 支持安全读取指定行列位置的单元格（自动映射合并单元格）
        if let cell = table.cell(atRow: 0, column: 0) {
            print("首格内容：\(cell.text)")
        }
    }
}
```

---

## 6. 校园公共服务（免登录 / 独立服务）

### 6.1 学校通知资讯与 PDF 附件

学校各类官方通知是公开的，**无需任何登录授权**，直接使用 `NoticeService`：

```swift
let noticeService = NoticeService()

// 1. 获取指定渠道的第一页（支持 .campus / .academicAffairs / .studentAffairs 等）
let page = try await noticeService.fetchPage(source: .academicAffairs, using: .shared)

for item in page.items {
    print("[\(item.publishedDate)] \(item.title)")
}

// 2. 翻页查询
if let nextURL = page.nextPageURL {
    let nextPage = try await noticeService.fetchPage(source: .academicAffairs, at: nextURL, using: .shared)
}

// 3. 查看通知详情（纯文本段落与图片列表）
if let first = page.items.first {
    let detail = try await noticeService.fetchDetail(first, using: .shared)
    print("正文内容：\n\(detail.text)")
    
    // 4. 若正文内包含官方原版 PDF 附件，可直接下载原始 Data
    if let pdfDoc = detail.documents.first {
        let pdfData = try await noticeService.fetchPDF(pdfDoc, using: .shared)
        // 可将 pdfData 写入本地临时文件并使用 QLPreviewController 原汁原味展示
    }
}
```

---

### 6.2 图书馆服务

> **接入提示**：目前学校新版统一身份认证尚未对移动端开放图书馆的静默单点登录。使用 `LibraryService` 查询读者借阅与欠费时，需要宿主应用先行提供已认证的图书馆 Cookie / URLSession。

```swift
let libService = LibraryService()

// 查询当前借阅列表、即将到期与罚款统计
let dashboard = try await libService.fetchDashboard(using: authenticatedLibrarySession)
print("当前借阅册数：\(dashboard.statistics.loanCount ?? 0)")
for loan in dashboard.currentLoans.items {
    print("书名：\(loan.title ?? "") | 应还日期：\(loan.dueDate ?? "")")
}
```

---

### 6.3 第二课堂成绩单

第二课堂使用学工系统自身会话。查询遇到未认证时，库会复用当前统一认证 Cookie，通过官方入口尝试一次 CAS SSO，再重读成绩单。统一认证已过期或要求交互时，仍需 App 处理 `SecondClassError.authenticationRequired`：

```swift
let transcript = try await SecondClassService().fetchTranscript(using: studentAffairsSession)
print("第二课堂总学分：\(transcript.earnedCredits)，评语：\(transcript.evaluation)")
```

---

### 6.4 校车时刻表

获取武汉科技大学校区通勤车运行时刻表（直接解析门户公开时刻表卡片）：

```swift
let shuttle = try await client.fetchCampusShuttleSchedule()
print("标题：\(shuttle.title)")
for dep in shuttle.departures {
    print("\(dep.operatingDays) | \(dep.origin) -> \(dep.destination) | 发车时间：\(dep.departureTime)")
}
```

---

## 7. 胖乖生活物联网（洗衣机）

胖乖生活（qiekj）为校园宿舍提供洗衣机/烘干机物联网服务，采用独立的手机号 + Token 机制，与学校教务体系无关。

### 7.1 独立身份认证

```swift
let authService = LaundryAuthService()

// 1. 发送短信验证码
try await authService.sendSMSCode(to: "13800000000")

// 2. 验证码换取持久化凭据（LaundryCredential 实现了 Codable）
let credential = try await authService.login(phone: "13800000000", smsCode: "123456")

// 3. 安全保存凭据（例如存入系统 Keychain）
let encoded = try JSONEncoder().encode(credential)

// 4. 后续冷启动恢复凭据
let restored = try await authService.restore(credential)
```

---

### 7.2 门店与空闲设备查询

**查询周边洗衣房与设备状态不需要用户登录凭据**：

```swift
let deviceService = LaundryDeviceService()

// 1. 查询附近洗衣房（支持黄家湖等校区经纬度）
let shopsPage = try await deviceService.fetchNearbyShops(page: 1)
guard let shop = shopsPage.items.first else { return }

// 2. 查询该洗衣房所有可用空闲洗衣机
// 已保存门店时可跳过第 1 步，直接用 try await deviceService.fetchInventory(shopID: savedID)
let inventory = try await deviceService.fetchInventory(for: shop)
print("门店：\(shop.name)，当前空闲设备：\(inventory.availableDevices.count) 台")
for washer in inventory.availableDevices {
    print("机号：\(washer.name)")
}
```

---

### 7.3 使用中订单与实时倒计时

用户启动洗衣机后，需要实时向用户展示剩余分钟数及订单状态：

```swift
let orderService = LaundryOrderService()

// 1. 获取当前用户正在运行的洗衣机订单
let runningSnapshots = try await orderService.fetchRunningWashers(credential: credential)

guard let running = runningSnapshots.first else {
    print("当前没有正在运行的洗衣任务")
    return
}

// 2. 初始化智能轮询监听器（LaundryOrderMonitor 为 Actor）
let monitor = LaundryOrderMonitor(
    orderID: running.order.id,
    credential: credential,
    initialSnapshot: running
)

// 3. UI 刷新定时器中调用：
let snapshot = try await monitor.currentSnapshot()

// 本地推算当前剩余秒数（UI 每秒刷新，纯数学计算，零网络消耗）
let secondsLeft = snapshot.remainingSeconds(at: Date())
print("剩余时间：\(secondsLeft ?? 0) 秒")
```

#### 智能动态轮询策略
`LaundryOrderMonitor` 内部设计了基于剩余时间的阶梯式缓存防抖算法，避免频繁对服务端造成风暴请求：

| 估算剩余时间 | 远端请求防抖缓存周期 |
|---|---|
| > 10 分钟 | 缓存 **120 秒** |
| 5 ~ 10 分钟 | 缓存 **60 秒** |
| 2 ~ 5 分钟 | 缓存 **30 秒** |
| <= 2 分钟 | **每次调用实时刷新远端**，捕捉结束瞬间 |

---

## 8. 错误处理与接入最佳实践

### 8.1 错误处理模式
WF 的公开业务错误通过 `LocalizedError` 提供中文提示。用具体枚举分支决定是否登录、重试或保留缓存，用 `localizedDescription` 展示原因。不要依赖提示文案或桥接后的 `NSError.code` 判断错误类别。避免记录完整的错误关联值，其中可能包含学校返回的消息或账号信息。

升级时请检查穷举的 `switch` 和只捕获 `invalidResponse`、`invalidPayload` 的代码。原有成员仍可使用，部分场景会抛出更具体的新成员。

```swift
do {
    let timetable = try await client.fetchTimetable(term: currentTerm)
} catch WUSTLoginClientError.notAuthenticated {
    // 明确的教务认证失效 -> 引导用户弹出登录界面
    showLoginSheet = true
} catch is CancellationError {
    return
} catch URLError.cancelled {
    return
} catch let error as URLError {
    // 网络连通性问题（如校园网离线、超时） -> 提示用户检查网络，不要误当作密码错误
    showToast("网络连接不可用：\(error.localizedDescription)")
} catch let error as SliderCaptchaError {
    // 滑块重试多次仍未通过 -> 可引导用户切换至 WKWebView 网页登录
    fallbackToWebLogin()
} catch {
    showToast(error.localizedDescription)
}
```

### 8.2 错误分类汇总

| 错误类型 | 产生原因 | 应对建议 |
|---|---|---|
| `WUSTLoginClientError.notAuthenticated` | 当前请求缺少有效 Session 或服务端 Session 已失效 | 弹窗展示登录视图引导用户重新登录 |
| `WUSTLoginClientError.operationInProgress` | 同一 Client 正在执行登录/短信流程 | 禁用登录按钮多次重复点击 |
| `WUSTLoginClientError.staleVerification` / `verificationMethodMismatch` | 验证已结束、被替换或当前方式不匹配 | 检查最新验证状态，避免提交旧验证码 |
| `AuthServerLoginError.responseFailure(reason)` | 认证页面来源、大小、编码或二次验证响应异常 | 展示具体原因，保留现有凭据 |
| `TimetableError.responseTooLarge` / `GradeError.responseTooLarge` / `ExamError.responseTooLarge` | 教务页面超过响应上限 | 保留先前数据，提示查看原网页 |
| `LibraryError.payloadFailure(reason)` | 借阅字段、列表或分页数据异常 | 保留缓存，按原因提示 |
| `LaundryQueryError.responseFailure(reason)` | 请求、设备、订单或响应解析失败 | 下单结果异常时先核对已有订单，避免重复下单 |
| `WUSTLoginClientError.studentIDMismatch` | 兼容旧调用保留，当前客户端不再抛出 | 无需为新版登录处理学号比对 |
| `AuthServerCredentialError.accountFrozen` | 学校明确提示账号已冻结或锁定 | 停止自动登录和凭据回退，提示用户按学校指引处理 |
| `AuthServerCredentialError.invalidCredentials` | 学校明确拒绝账号或密码 | 提示核对输入 |
| `AuthServerLoginError` | 表单、HTTP、额外认证或教务会话未建立 | 按类型处理；`gatewayVerificationRequired` 展示官方网页登录，见 [登录错误分类](Login.md#登录失败分类与官方网页兜底) |
| `UndergraduateAuthServiceError` | Cookie 来源、作用域、复制或会话校验异常 | 按阶段排查，不能全部视为密码错误；详见登录错误分类 |
| `WUSTNetworkError` | IPv4 回环连接启动失败或自定义代理配置冲突 | 检查网络权限/配置，必要时显式允许 IPv6 |
| `SliderCaptchaError` | 滑块识别置信度不足或被服务端风控拦截 | 适当重试，或走 `UndergraduateWebLogin` 网页备选链路 |
| `LaundryAuthError.loginRequired` | 胖乖 Token 过期失效 | 引导用户重新输入手机号获取短信验证码 |

### 8.3 数据持久化最佳实践
- **敏感凭据安全**：用户的教务密码不建议存入本地磁盘。胖乖的 `LaundryCredential` 包含用户 Token，请使用系统 **Keychain** 进行加密存储。
- **课表离线缓存**：`Timetable`、`AcademicTerm`、`TeachingCalendar` 均严格实现了 `Codable` 与 `Sendable`。建议拉取成功后存入 App 本地数据库或本地 JSON 缓存文件，在无网络时保证课表依然可秒级离线渲染。
- **生命周期管理**：App 进入后台切回前台时，可异步调用一次 `client.ensureSession()` 进行静默探活，若未失效则平滑继续，失效则优雅提示。

---

## 9. 核心 API 与模型速查表

### 9.1 核心类型一览

| 类型名称 | 角色 | 关键成员属性 / 方法 |
|---|---|---|
| `WUSTLoginClient` | 教务统一入口 Actor | `loginWithAuthServer`、`ensureSession`、`fetchTimetable`、`fetchGrades`、`logout` |
| `StudentInfo` | 学籍基本信息模型 | `name`、`studentID`、`college`、`major`、`className`、`idNumber` |
| `Timetable` | 课表模型 | `term: AcademicTerm`、`meetings: [CourseMeeting]`、`meetings(inWeek:on:)` |
| `CourseMeeting` | 单门/单次课程安排 | `name`、`weekday`、`weeks: [Int]`、`sections: [Int]`、`location`、`teacher` |
| `TeachingCalendar` | 教学周历校准模型 | `referenceWeek`、`range(ofWeek:)`、`week(containing:)`、`date(inWeek:on:)` |
| `GradeReport` | 成绩单模型 | `query: GradeQuery`、`records: [GradeRecord]`、`columns: [String]` |
| `ExamSchedule` | 考试安排模型 | `query: ExamQuery`、`arrangements: [ExamArrangement]` |
| `NoticeService` | 学校公开通知服务 | `fetchPage(source:at:using:)`、`fetchDetail(_:using:)`、`fetchPDF(_:using:)` |
| `LaundryDeviceService`| 胖乖设备服务 | `fetchNearbyShops(page:)`、`fetchInventory(for:)`、`fetchInventory(shopID:shopName:)` |
| `LaundryOrderMonitor` | 胖乖订单倒计时 Actor | `currentSnapshot()`（智能阶梯防抖缓存） |

### 9.2 常用模型协议支持

| 模型 | Sendable | Codable | Hashable / Identifiable |
|---|:---:|:---:|:---:|
| `StudentInfo` | ✅ | ❌（纯业务承载） | ❌ |
| `Timetable` / `CourseMeeting` | ✅ | ✅ | ✅ |
| `TeachingCalendar` / `AcademicDate` | ✅ | ✅ | ✅ |
| `GradeReport` / `GradeRecord` | ✅ | ✅ | ✅ |
| `ExamSchedule` / `ExamArrangement` | ✅ | ✅ | ✅ |
| `CreditProgress` | ✅ | ✅ | ✅ |
| `TrainingPlan` | ✅ | ✅ | ✅ |
| `NoticeSummary` / `NoticePage` | ✅ | ✅ | ✅ |
| `LaundryCredential` | ✅ | ✅ | ✅ |
| `LaundryShop` / `LaundryWasher` | ✅ | ✅ (Decodable) | ✅ (Identifiable) |
| `LaundryOrder` | ✅ | ✅ (Decodable) | ✅ (Identifiable) |

### 个人中心昵称与身份二维码

```swift
let nickname = try await client.fetchStudentNickname()
let qr = try await client.fetchIdentityQRCode()
```

`qr.imageData` 交给 App 展示，使用 `qr.expiresAt` 安排可见页面的刷新，离开页面停止请求。当前账号真实浏览器观测为约 15 秒，但每次以服务器 validTime 为准。详见 [个人中心接口](PersonalCenter.md)。身份码不存储、不打印；需要重新认证时处理 `PersonalCenterError.authenticationRequired`。

### 热水器后付费与一卡通

`ShowerPaymentService.createSettlement(preOrderNo:credential:)` 将设备预生成号转成正式订单；`prepareCampusCardPayment(orderID:credential:)` 固定使用一卡通 1501，返回 `CampusCardPayment.cashierURL` 由 App 承载官方收银台。支付回调后用 `fetchPaymentStatus(orderID:credential:)` 核对服务端状态。未自动解锁、扣费或重试支付，详见 [接入流程与验收边界](ShowerPayment.md)。

### 希冀首页任务

参见[希冀登录、会话恢复与首页任务](Educg.md)。

### PTA（拼题 A）武科大题目集

使用 PTA 独立邮箱或中国大陆手机号和密码。按 PTA 账号将会话快照保存在 Keychain，切换账号时使用新的客户端。恢复失败返回 nil 才表示需要登录，网络错误由调用方保留快照后重试。

```swift
let client = try await PTAClient.login(account: account, password: password)
let snapshot = client.sessionSnapshot()
let active = try await client.fetchCourseTasks()
let all = try await client.fetchCourseTasks(includeClosed: true)
```

下次使用 `try await PTAClient.restoreSession(snapshot)` 恢复会话。密码登录前会在同一会话中请求 `/api/u/current` 初始化 Cookie。网关返回 `GATEWAY_WRONG_CAPTCHA` 时抛出 `PTAError.captchaRequired`，登录返回 `requireMfa: true` 时抛出 `PTAError.mfaRequired`。两者均应暂停自动续登，保留凭据，用户主动选择官方登录时可展示 `PTALoginView`，从回调接收 `Result<PTAClient, Error>`。网页登录的快照不含输入账号，宿主应单独关联账户。

实验性自动验证（macOS/iOS）：传入 `automaticallyVerifyCaptcha: true`。仅在网关明确要求验证码时，用不含凭据的独立临时 WKWebView 加载腾讯官方 SDK；匹配精灵图内部纹理，探测位移增益，由 Swift 侧定时分步移动（配置时长约 0.85 秒，另有 IPC 和 SDK 开销），只有官方成功回调返回 `ticket`、`randStr` 后才在原 HTTP 会话中重试一次。无成功回调、无法匹配、超时或无前台 iOS 场景时返回 `captchaRequired`，不循环提交密码。已有有效快照仍应优先恢复，不需重新登录。

此选项默认关闭，仍属实验功能。2026-12-18 已在独立 macOS WKWebView 使用库内实际源码连续两次取得腾讯官方成功回调，确认 ticket、randStr 非空；未记录票据内容、未提交账号密码，也未完成真实账号的 WF 静默登录或 iOS 真机验收。匹配器仍可能因纹理不足而拒绝挑战，不提供稳定通过率或快速模式保证。PTA 匹配器独立，未修改学校和智慧树算法。3 项 PTA 测试（含真实匿名精灵图回归、票据字段编码）和 iOS 模拟器库构建通过。

修复记录：原先将 mousemove 发到 document，事件不会向下传到 tcOperation 的监听器，10 像素试探实际移动为 0；现从滑块元素发出并向上冒泡。页面异步拖动返回 false 曾被忽略，且屏幕外 WebView 的页面定时器导致等待；现由 Swift 侧安排移动，先实测增益，再拖动并等待官方回调。`PTAAutomaticCaptcha.diagnostic` 仅提供阶段，不包含凭据或票据。

题目集按平台机构名精确匹配武汉科技大学，排除教材和市场资源。默认保留即将开放和已开放的题目集，按关闭时间、名称、ID 排序。时间字段是绝对时间，显示时使用北京时间。互评作业可另有提交和评审截止时间。用 `status(at:)` 判断开放状态，`hasStarted` 仅表示是否开考，缺少相关数据时为 nil。来源班级取自题目集的用户组。列表接口不进入作答页。

如确需核对校园身份，单独调用 `try await client.fetchBoundStudents()` 获取武科大绑定的学号和姓名。不要记录凭据、快照或个人信息。
