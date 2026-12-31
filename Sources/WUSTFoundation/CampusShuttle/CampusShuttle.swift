import Foundation

/// 读取校车时刻表或解析已渲染的校车页面。
public enum CampusShuttle {
    /// 服务公布的时刻表地址。
    public static let scheduleURL = CampusShuttlePortal.primary.scheduleURL
    /// 主时刻表不可用时的备用入口。
    public static let backupScheduleURL = CampusShuttlePortal.backup.scheduleURL

    /// Reads the timetable already displayed by the official portal in a browser.
    public static func parseRenderedSchedule(_ html: String) throws -> CampusShuttleSchedule {
        do { return try parseRenderedScheduleCore(html) }
        catch { throw WUSTOperation.shuttle.outward(error) }
    }

    static func parseRenderedScheduleCore(_ html: String) throws -> CampusShuttleSchedule {
        guard html.utf8.count <= 256_000 else { throw CampusShuttleError.invalidSchedule }
        return try CampusShuttleParser().parse(html)
    }
}

enum CampusShuttlePortal: String, Sendable {
    case primary = "portal.wust.edu.cn"
    case backup = "portaltest.wust.edu.cn"

    var origin: String { "https://\(rawValue)" }
    var baseURL: URL { URL(string: origin + "/")! }
    var scheduleURL: URL {
        URL(string: origin + (self == .primary ? "/#/index70" : "/#/xcxq"))!
    }

    /// The portal callback can emit an HTTP home-page Location behind its TLS proxy.
    /// Upgrade this one known navigation before URLSession sends anything; keep all other
    /// HTTP redirects subject to the caller's normal rejection policy.
    static func secureCallbackRequest(_ request: URLRequest, from response: HTTPURLResponse) -> URLRequest? {
        guard let source = response.url, let host = source.host,
              let portal = Self(rawValue: host), portal.contains(source), source.path == "/shiro-cas",
              [301, 302, 303].contains(response.statusCode),
              let target = request.url, target.scheme == "http", target.host == host,
              target.port == nil || target.port == 80, target.path == "/" || target.path.isEmpty,
              target.user == nil, target.password == nil,
              request.httpMethod == "GET" || request.httpMethod == "HEAD",
              request.httpBody == nil, request.httpBodyStream == nil,
              var components = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.port = nil
        guard let url = components.url else { return nil }
        var upgraded = request
        upgraded.url = url
        return upgraded
    }

    func contains(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == rawValue && (url.port ?? 443) == 443
            && url.user == nil && url.password == nil
    }
}

/// 校车班次、时刻表标题和服务说明。
public struct CampusShuttleSchedule: Codable, Hashable, Sendable {
    /// 条目的展示标题。
    public let title: String
    /// 符合该线路的发车安排。
    public let departures: [CampusShuttleDeparture]
    /// 源记录附带的备注。
    public let notes: [String]
}

/// 一个班次的运行日期、起终点、发车时间和线路。
public struct CampusShuttleDeparture: Codable, Hashable, Sendable {
    /// 服务公布的运行日期说明。
    public let operatingDays: String
    /// 班车始发站。
    public let origin: String
    /// 班车终点站。
    public let destination: String
    /// 班车发车时间。
    public let departureTime: String
    /// 班车行驶路线。
    public let route: String
}

/// 校车门户认证、内容读取或时刻表结构异常。
public enum CampusShuttleError: Error, Equatable, Sendable, LocalizedError {
    /// 门户未接受当前登录会话，无法读取校车时刻表。
    case authenticationRequired
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 请求未被接受，关联值为服务返回的业务状态码。
    case rejected(Int)
    /// 门户校车表格格式无法识别。
    case invalidSchedule

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: return "门户未接受当前登录会话，无法读取校车时刻表。"
        case .unexpectedStatusCode(let code): return "门户校车查询失败（HTTP \(code)）。"
        case .rejected(let code): return "门户拒绝校车查询（业务码 \(code)）。"
        case .invalidSchedule: return "门户校车表格格式无法识别。"
        }
    }
}
