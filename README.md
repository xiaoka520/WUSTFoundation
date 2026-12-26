# WUSTFoundation

面向 Apple 平台的武汉科技大学 Swift Package，提供统一身份认证、本科教务、校园服务及胖乖生活接口。

支持 iOS 15+、macOS 15+、visionOS 1+，构建需要 Swift 6.4 或更新版本。首次接入可参考 [开发者接入指南](Documentation/Manual.md)。

## 功能支持

| 功能 | 支持范围 | 接入文档 |
| --- | --- | --- |
| 统一身份认证 | 密码登录（自动或手动滑块）、手机短信登录、官方网页登录。支持校外短信、企业微信和 OTP 安全令牌二次验证，OTP 可使用本机或 iCloud 钥匙串 | [登录与会话](Documentation/Login.md)、[站点恢复](Documentation/SchoolSiteSessions.md) |
| 找回密码 | 手机短信、邮件链接和企业微信验证码 | [找回密码](Documentation/Login.md#找回密码) |
| 学校通行密钥 | 登记、登录和移除，支持系统用户验证及可选 iCloud 钥匙串同步的软件凭据 | [通行密钥](Documentation/Login.md#通行密钥学校生物识别登录) |
| 学校与教务会话 | 按账号隔离会话，按需恢复教务会话。教务暂不可用时，可继续使用已认证的独立校园服务 | [登录与会话](Documentation/Login.md) |
| 学生资料与身份码 | 本科生基本信息、头像、个人中心昵称和学校身份二维码。身份码提供场景及过期时间 | [学生信息](Documentation/Manual.md#51-学生基本信息)、[昵称与身份码](Documentation/PersonalCenter.md) |
| 本科课表与教学周 | 学期选择、课程安排、按周筛选、教室编号转换、教学周与日期范围校准 | [课表](Documentation/Timetable.md)、[教学周](Documentation/TeachingCalendar.md) |
| 本科成绩与考试 | 课程成绩筛选、统一安排考试和自主申请考试查询。已有真实查询记录 | [成绩](Documentation/Grades.md)、[考试安排](Documentation/Exams.md) |
| 本科教学评价 | 学生评价批次、课程状态、数值问卷、暂存与提交。写入仅做离线验证 | [教学评价](Documentation/TeachingEvaluation.md) |
| 本科培养方案与学分 | 培养方案正文和合并表格、毕业学分进度、历史统计与修读明细 | [培养方案](Documentation/TrainingPlan.md)、[学分完成情况](Documentation/CreditProgress.md) |
| 第二课堂 | 成绩单、分类学分要求、已获学分和评价。已有真实查询记录 | [第二课堂成绩单](Documentation/SecondClass.md) |
| 智慧树登录 | 仅支持武科大统一认证，隔离平台会话，支持已验证快照恢复 | [智慧树登录](Documentation/Zhihuishu.md) |
| WE Learn 随行课堂 | 外教社账号密码、Apple 授权和未完成任务查询（任务接口待联调） | [WE Learn 登录](Documentation/WeLearn.md) |
| 超星作业通知 | 按标题前缀和截止时间筛选个人收件箱，待真实账号联调 | [超星作业通知](Documentation/Chaoxing.md) |
| 学校通知 | 校园、教务、学工、科研、研究生院五个通知源，支持分页、详情纯文本和 PDF 附件 | [学校通知](Documentation/Notices.md) |
| 图书馆 | 只读查询借阅、即将到期、滞纳金、请求与书单，按需尝试 CAS 会话恢复 | [图书馆](Documentation/Library.md) |
| 校车 | 查询门户校车时刻表，按需尝试恢复门户会话 | [校车时刻表](Documentation/CampusShuttle.md) |
| 一卡通（YKT） | 使用学工号和校园卡密码独立登录，支持图形验证码识别与手动输入、会话恢复、按需换发令牌和校园卡余额查询 | [一卡通接入](Documentation/CampusCard.md)、[验证码识别](Documentation/CampusCardCaptcha.md) |
| 宿舍电费 | 查询照明与空调电表的剩余电量、单价和电费余额，支持逐级选房、跨会话恢复电表书签和设置学校默认电表 | [选房与查电](Documentation/CampusCard.md#手动选择电表)、[设置默认电表](Documentation/CampusCard.md#保存学校默认电表) |
| 胖乖生活登录与洗衣查询 | 短信或官方网页登录、凭据复用、门店和空闲洗衣机查询、使用中订单与剩余时间 | [胖乖生活登录与洗衣查询](Documentation/LaundryLogin.md) |
| 胖乖设备扫码与洗衣下单 | 解析设备二维码、读取详情和模式、创建洗衣订单、准备一卡通预支付、查询订单状态 | [扫码与支付接入](Documentation/LaundryDeviceStart.md) |
| 胖乖热水与饮水 | 沐浴热水器与饮水机解锁，饮水状态查询和结束用水，沐浴热水后付费订单和一卡通收银台接入 | [设备服务](Sources/WUSTFoundation/Laundry/ShowerUnlockService.swift)、[热水后付费](Documentation/ShowerPayment.md) |

个人中心已在官方网页核对，原生完整链路仍待验收。图书馆真实账号静默换票与借阅、校车真实门户会话、胖乖实际支付与设备运行仍待验收。

## 一卡通与宿舍电费

一卡通使用独立账号会话，无需学校 CAS。首次登录后，卡余额和电表查询共用同一个 `CampusCardClient`。未绑定宿舍也能单独查卡余额。

```swift
let challenge = try await CampusCardLogin.challenge()
let client = try await challenge.login(account: studentID, password: campusCardPassword)
let balance = try await client.cardBalance()
let meter = try await client.electricity()
```

`electricity()` 读取学校默认表，`electricity(at:)` 只读查询所选电表。只有显式调用 `bindElectricity(at:)` 才会修改学校默认表。已实测分别查询照明和空调电表、切换默认表并恢复原绑定。

学校未返回电费金额时，`meter.balance` 为 `nil`。若有剩余电量和单价，可将 `meter.estimatedBalance` 标为估算金额。校园卡余额与电费金额分开显示。

## 待支持

- 研究生教务、学校日历与调休安排
- [watchOS 核心功能](Documentation/WatchOSPlan.md)

## 演示与测试

- `swift run WUSTDemo` 运行学校登录及校园业务命令行演示。
- `swift run WUSTLaundryDemo` 运行胖乖生活命令行演示。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` 运行本地回归测试。

宿主 App 负责界面、相机、支付交互及凭据存储策略。包负责认证协议、会话管理和业务数据解析。
