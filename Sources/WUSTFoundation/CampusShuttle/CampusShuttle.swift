import Foundation

public enum CampusShuttle {
    public static let scheduleURL = CampusShuttlePortal.primary.scheduleURL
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

public struct CampusShuttleSchedule: Codable, Hashable, Sendable {
    public let title: String
    public let departures: [CampusShuttleDeparture]
    public let notes: [String]
}

public struct CampusShuttleDeparture: Codable, Hashable, Sendable {
    public let operatingDays: String
    public let origin: String
    public let destination: String
    public let departureTime: String
    public let route: String
}

public enum CampusShuttleError: Error, Equatable, Sendable, LocalizedError {
    case authenticationRequired
    case unexpectedStatusCode(Int)
    case rejected(Int)
    case invalidSchedule

    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: return "门户未接受当前登录会话，无法读取校车时刻表。"
        case .unexpectedStatusCode(let code): return "门户校车查询失败（HTTP \(code)）。"
        case .rejected(let code): return "门户拒绝校车查询（业务码 \(code)）。"
        case .invalidSchedule: return "门户校车表格格式无法识别。"
        }
    }
}
