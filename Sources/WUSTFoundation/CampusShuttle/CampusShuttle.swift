import Foundation

public enum CampusShuttle {
    public static let scheduleURL = CampusShuttlePortal.primary.scheduleURL
    public static let backupScheduleURL = CampusShuttlePortal.backup.scheduleURL

    /// Reads the timetable already displayed by the official portal in a browser.
    public static func parseRenderedSchedule(_ html: String) throws -> CampusShuttleSchedule {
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

public enum CampusShuttleError: Error, Equatable, Sendable {
    case authenticationRequired
    case unexpectedStatusCode(Int)
    case rejected(Int)
    case invalidResponse
    case invalidSchedule
}
