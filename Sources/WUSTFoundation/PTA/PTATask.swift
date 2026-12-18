import Foundation

public struct PTATask: Codable, Sendable, Identifiable, Equatable {
    public struct Group: Codable, Sendable, Identifiable, Equatable {
        public let id: String
        public let name: String
        public let type: String?
    }

    public enum Status: String, Codable, Sendable { case upcoming, open, closed }

    public let id: String
    public let title: String
    public let organizationName: String
    public let ownerNickname: String?
    public let groups: [Group]
    /// PTA's original problem set type. EXERCISE may also be used for a final exam.
    public let type: String?
    public let timeType: String?
    public let startTime: Date?
    public let deadline: Date?
    public let submitDeadline: Date?
    public let reviewDeadline: Date?
    /// Whether an attempt exists. This does not indicate submission or completion.
    public let hasStarted: Bool?

    public var url: URL { URL(string: "https://pintia.cn/problem-sets/\(id)/exam")! }

    public func status(at date: Date = Date()) -> Status {
        if let deadline, date >= deadline { return .closed }
        if let startTime, date < startTime { return .upcoming }
        return .open
    }
}

public struct PTAStudent: Decodable, Sendable, Equatable {
    public let studentNumber: String
    public let name: String
}

struct PTAPage: Decodable {
    struct Entry: Decodable {
        let id: String
        let name, organizationName, ownerNickname, type, timeType: String?
        let startAt, endAt: String?
    }
    struct Groups: Decodable { let items: [PTATask.Group] }
    struct Homework: Decodable {
        struct Review: Decodable { let submitDeadline, reviewDeadline: String? }
        let peerReviewConfig: Review?
    }

    let total: Int
    let problemSets: [Entry]
    let userGroupsByProblemSetId: [String: Groups]?
    let examIdByProblemSetId: [String: String]?
    let homeworkByProblemSetId: [String: Homework]?

    func tasks() throws -> [PTATask] {
        func date(_ raw: String?) throws -> Date? {
            guard let raw else { return nil }
            if let value = try? Date(raw, strategy: .iso8601) { return value }
            guard let value = try? Date(raw, strategy: .iso8601.time(includingFractionalSeconds: true))
            else { throw PTAError.invalidResponse }
            return value
        }
        return try problemSets.compactMap { entry in
            guard entry.organizationName == PTAClient.school, entry.type != "BOOK",
                  entry.type != "MARKET" else { return nil }
            let id = entry.id
            guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }),
                  let title = entry.name, !title.isEmpty else { throw PTAError.invalidResponse }
            let permanent = entry.timeType == "ALWAYS_AVAILABLE"
            let start = permanent ? nil : try date(entry.startAt)
            let end = permanent ? nil : try date(entry.endAt)
            guard permanent || end != nil else { throw PTAError.invalidResponse }
            let review = homeworkByProblemSetId?[id]?.peerReviewConfig
            return PTATask(id: id, title: title, organizationName: PTAClient.school,
                           ownerNickname: entry.ownerNickname, groups: userGroupsByProblemSetId?[id]?.items ?? [],
                           type: entry.type, timeType: entry.timeType, startTime: start, deadline: end,
                           submitDeadline: try date(review?.submitDeadline),
                           reviewDeadline: try date(review?.reviewDeadline),
                           hasStarted: examIdByProblemSetId.map { !($0[id] ?? "").isEmpty })
        }
    }
}
