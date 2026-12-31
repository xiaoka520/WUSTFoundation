import Foundation
/// 题集对应的任务及其开放和截止信息。
public struct PTATask: Codable, Sendable, Identifiable, Equatable {
    /// 题集所属的教学班或用户分组。
    public struct Group: Codable, Sendable, Identifiable, Equatable {
        /// 当前资源在所属业务范围内的标识。
        public let id: String
        /// 供界面展示的名称。
        public let name: String
        /// 服务使用的类型信息。
        public let type: String?
    }
    /// 相对于指定时刻的题集开放状态。
    public enum Status: String, Codable, Sendable {
        /// 任务尚未开放。
        case upcoming
        /// 任务已开放。
        case open
        /// 任务已关闭。
        case closed
    }
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 条目的展示标题。
    public let title: String
    /// 题集所属单位名称。
    public let organizationName: String
    /// 记录所属用户昵称。
    public let ownerNickname: String?
    /// 服务返回的分组。
    public let groups: [Group]
    /// 服务使用的类型信息。
    public let type: String?
    /// 任务时间限制的原始类型。
    public let timeType: String?
    /// 服务返回的开始时间。
    public let startTime: Date?
    /// 服务给出的截止时间。
    public let deadline: Date?
    /// 任务提交截止时间。
    public let submitDeadline: Date?
    /// 互评截止时间。
    public let reviewDeadline: Date?
    /// 是否已开始执行。
    public let hasStarted: Bool?
    /// 当前记录对应的访问地址。
    public var url: URL { URL(string: "https://pintia.cn/problem-sets/\(id)/exam")! }
    /// 按指定时刻判断题集是否尚未开始、开放或已结束。
    public func status(at date: Date = Date()) -> Status {
        if let deadline, date >= deadline { return .closed }
        if let startTime, date < startTime { return .upcoming }
        return .open
    }
}
/// PTA 账号关联的学生学号和姓名。
public struct PTAStudent: Decodable, Sendable, Equatable {
    /// 服务返回的学号，禁止写入日志。
    public let studentNumber: String
    /// 供界面展示的名称。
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
    private enum CodingKeys: CodingKey {
        case total, problemSets, userGroupsByProblemSetId, examIdByProblemSetId, homeworkByProblemSetId
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        total = try fields.decode(FlexibleInteger.self, forKey: .total).value
        problemSets = try fields.decode([Entry].self, forKey: .problemSets)
        guard total >= problemSets.count else {
            throw DecodingError.dataCorruptedError(forKey: .total, in: fields, debugDescription: "Invalid problem set count")
        }
        userGroupsByProblemSetId = try fields.decodeIfPresent([String: Groups].self, forKey: .userGroupsByProblemSetId)
        examIdByProblemSetId = try fields.decodeIfPresent([String: WireText].self, forKey: .examIdByProblemSetId)?.mapValues(\.value)
        homeworkByProblemSetId = try fields.decodeIfPresent([String: Homework].self, forKey: .homeworkByProblemSetId)
    }
    let total: Int
    let problemSets: [Entry]
    let userGroupsByProblemSetId: [String: Groups]?
    let examIdByProblemSetId: [String: String]?
    let homeworkByProblemSetId: [String: Homework]?
    func tasks() throws -> [PTATask] {
        func date(_ raw: String?, field: StaticString) throws -> Date? {
            guard let raw else { return nil }
            guard let value = JSONScalar.campusDate(raw) else { throw WUSTOperation.ptaTasks.issue(.format, field) }
            return value
        }
        return try problemSets.compactMap { entry in
            guard entry.organizationName == PTAClient.school, entry.type != "BOOK",
                  entry.type != "MARKET" else { return nil }
            let id = entry.id
            guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw WUSTOperation.ptaTasks.issue(.format, "problemSets.id")
            }
            guard let title = entry.name, !title.isEmpty else { throw WUSTOperation.ptaTasks.issue(.missing, "problemSets.name") }
            let permanent = entry.timeType == "ALWAYS_AVAILABLE"
            let start = permanent ? nil : try date(entry.startAt, field: "problemSets.startAt")
            let end = permanent ? nil : try date(entry.endAt, field: "problemSets.endAt")
            if let start, let end, end < start { throw WUSTOperation.ptaTasks.issue(.inconsistent, "problemSets.endAt") }
            let review = homeworkByProblemSetId?[id]?.peerReviewConfig
            return PTATask(id: id, title: title, organizationName: PTAClient.school,
                           ownerNickname: entry.ownerNickname, groups: userGroupsByProblemSetId?[id]?.items ?? [],
                           type: entry.type, timeType: entry.timeType, startTime: start, deadline: end,
                           submitDeadline: try date(review?.submitDeadline, field: "homeworkByProblemSetId.peerReviewConfig.submitDeadline"),
                           reviewDeadline: try date(review?.reviewDeadline, field: "homeworkByProblemSetId.peerReviewConfig.reviewDeadline"),
                           hasStarted: examIdByProblemSetId.map { !($0[id] ?? "").isEmpty })
        }
    }
}

extension PTAPage.Entry {
    private enum CodingKeys: CodingKey {
        case id, name, organizationName, ownerNickname, type, timeType, startAt, endAt
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(WireText.self, forKey: .id).value
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        organizationName = try fields.decodeIfPresent(String.self, forKey: .organizationName)
        ownerNickname = try fields.decodeIfPresent(String.self, forKey: .ownerNickname)
        type = try fields.decodeIfPresent(String.self, forKey: .type)
        timeType = try fields.decodeIfPresent(String.self, forKey: .timeType)
        startAt = try fields.optionalWireText(forKey: .startAt)
        if organizationName == PTAClient.school, type != "BOOK", type != "MARKET", timeType != "ALWAYS_AVAILABLE" {
            endAt = try fields.decode(WireText.self, forKey: .endAt).value
        } else {
            endAt = try fields.optionalWireText(forKey: .endAt)
        }
    }
}

extension PTAPage.Homework.Review {
    private enum CodingKeys: CodingKey { case submitDeadline, reviewDeadline }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        submitDeadline = try fields.optionalWireText(forKey: .submitDeadline)
        reviewDeadline = try fields.optionalWireText(forKey: .reviewDeadline)
    }
}

extension PTATask.Group {
    /// 解码题集所属分组的标识、名称和可选类型，保留字符串标识的前导零。
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(WireText.self, forKey: .id).value
        name = try fields.decode(String.self, forKey: .name)
        type = try fields.decodeIfPresent(String.self, forKey: .type)
    }
}
