# 第二课堂成绩单

## App 调用

```swift
let transcript = try await client.fetchSecondClassTranscript()
```

Client 复用当前登录 URLSession。先尝试读取学工业务接口；遇到未认证响应时，GET 官方第二课堂入口，允许学校在同一 Cookie 容器中执行 HTTPS CAS 重定向，再重新初始化应用并读取成绩单。每次调用最多恢复一次，后续调用可直接复用已建立的学工会话；不缓存额外密码、不使用旧 TGT 换票接口。

统一认证会话仍有效时可由学校静默 SSO 建立学工会话。仅有教务 Cookie、统一认证会话已失效，或学校要求交互验证时，仍抛出 `SecondClassError.authenticationRequired`，App 应提示用户完成学校登录，不能把它当空成绩单或使教务会话失效。网络、HTTP 服务器错误和业务拒绝保留原错误，不触发无限登录重试。

底层 `SecondClassService.fetchTranscript(using:)` 也执行相同恢复流程，传入的会话必须保留正常统一认证 Cookie。恢复成功以配置接口和两次成绩 JSON 请求通过为准，入口页面返回 200 不单独视为登录成功。原有调用方法和返回模型不变。

## 返回内容

`SecondClassTranscript` 提供分类学分、素质发展总学分和服务器评价。字段均为结构化值，App 可自行绘制进度条。

| 字段 | 含义 |
| --- | --- |
| `categories` | 有学分要求的分类 |
| `earnedCredits` | 服务器返回的素质发展总学分 |
| `evaluation` | 服务器给出的评价文本 |

每个分类提供 `id`、`name`、`requiredCredits`、`earnedCredits` 和 `requirements`。每项 requirement 提供 `kind`（required 或 elective）、`requiredCredits`、`earnedCredits`、`remainingCredits` 和 `isCompleted`。

所有学分使用 Decimal。requirements 会过滤要求学分等于 0 的项目，整个分类都没有学分要求时也会过滤。0/2 会保留，0/0 会过滤。选修已获学分采用网页显示的 xxyxxfR 字段。

以下为虚构的返回示例。

```json
{
  "categories": [
    {
      "id": "example",
      "name": "文化艺术与身心发展",
      "requiredCredits": 2,
      "earnedCredits": 0,
      "requirements": [
        {"kind": "elective", "requiredCredits": 2, "earnedCredits": 0}
      ]
    }
  ],
  "earnedCredits": 0,
  "evaluation": "不及格"
}
```

示例为返回模型经 JSONEncoder 编码后的字段。remainingCredits 和 isCompleted 是计算属性，App 读取 Swift 对象时可直接使用。

## 数据来源与验证

查询入口为 https://xg.wust.edu.cn/xsfw/sys/dektapp/*default/index.do#/cjdcx。

先以空请求体 POST 访问应用初始化接口，取得当前应用的 _WEU Cookie。
`/xsfw/sys/swpubapp/indexmenu/getAppConfig.do?appId=5446046383738452&appName=dektapp`

随后使用同一个 URLSession，以空请求体 POST 查询学分。

- `/xsfw/sys/dektapp/modules/cjdcxManage/getCj.do` 返回分类要求和已获学分。
- `/xsfw/sys/dektapp/modules/cjdcxManage/getSzfzpj.do` 返回总学分和评价。

当前接口覆盖上述学分汇总。活动明细、勋章、雷达图及学生基本资料需要各自的接口。

接口与字段已在登录的 Safari 页面核对。应用初始化顺序、数值解码和零要求过滤有离线回归测试，包内真实账号换票与读取仍需运行 Demo 验证。

## Demo

运行 WUSTDemo，登录或恢复后选择菜单 14。控制台输出总学分、评价和各分类的要求、已获学分。认证或网络错误通过 throws 传递，Demo 仅输出安全的状态和业务码。
