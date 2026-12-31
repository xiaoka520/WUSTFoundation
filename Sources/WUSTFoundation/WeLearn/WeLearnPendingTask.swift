import Foundation
/// 一门课程中的未完成任务及其可选截止时间。
public struct WeLearnPendingTask: Sendable, Identifiable, Equatable {
    /// 课程在所属服务内的标识。
    public let courseID: String
    /// 课程名称。
    public let courseName: String
    /// 课程中的任务标识。
    public let taskID: String
    /// 条目的展示标题。
    public let title: String
    /// 当前记录所属的业务类型。
    public let kind: String
    /// 上海时区的截止时间。仅在接口未提供截止时间时为空。
    public let deadline: Date?
    /// 当前资源在所属业务范围内的标识。
    public var id: String { "\(courseID):\(taskID)" }
}
/// 待办查询被拒、列表不完整或任务字段异常。
public enum WeLearnTaskError: LocalizedError, Sendable, Equatable {
    /// 请求未被接受，关联值为服务返回的业务状态码。
    case rejected(Int)
    /// WE Learn 任务列表不完整，请稍后刷新。
    case incompleteList
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .rejected(let code): "WE Learn 未接受任务查询（\(code)）。"
        case .incompleteList: "WE Learn 任务列表不完整，请稍后刷新。"
        }
    }
}
extension WeLearnPendingTask {
    private typealias Row = [String: Any]
    private static let home = URL(string: "https://welearn.sflep.com/student/index.aspx")!
    private static func endpoint(_ path: String) -> URL {
        URL(string: path, relativeTo: home)!.absoluteURL
    }
    private static func int(_ value: Any?) -> Int? {
        JSONScalar.integer(value)
    }
    private static func read(_ url: URL, from referer: URL, using session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        var req = URLRequest(url: url)
        req.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        if url.path.hasPrefix("/ajax/") {
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        let (data, response) = try await HTTPTransport().bounded(req, limit: 4_000_000, using: session)
        guard let http = response as? HTTPURLResponse else { throw WUSTOperation.weLearnTasks.issue(.unexpectedContent, "http") }
        if WeLearnClient.requiresLogin(http) { throw WeLearnLoginError.sessionNotConfirmed }
        switch http.statusCode {
        case 200:
            try ParsingDiagnostics.inspectPage(data)
            if url.path.hasPrefix("/ajax/"), ParsingDiagnostics.shape(data) == .html {
                throw WUSTOperation.weLearnTasks.issue(.unexpectedContent, "ajax")
            }
            return data
        default: throw WeLearnLoginError.httpStatus(http.statusCode)
        }
    }
    private static func json(_ data: Data) throws -> Row {
        let obj = try WUSTOperation.weLearnTasks.object(data)
        guard let code = int(obj["ret"]) else {
            throw WUSTOperation.weLearnTasks.badField(obj["ret"], "ret", expected: Int.self)
        }
        guard code == 0 else { throw WeLearnTaskError.rejected(code) }
        return obj
    }
    static func taskParameters(_ html: String, courseID: Int) throws -> String {
        let pattern = #"action=gettasklist&cid=([0-9]+)&classid=([0-9]+)&uid=([0-9]+)&"#
        let text = html as NSString
        guard let match = try NSRegularExpression(pattern: pattern)
            .firstMatch(in: html, range: NSRange(location: 0, length: text.length)),
              text.substring(with: match.range(at: 1)) == String(courseID),
              let group = Int(text.substring(with: match.range(at: 2))), group > 0,
              let user = Int(text.substring(with: match.range(at: 3))), user > 0 else {
            throw WUSTOperation.weLearnTasks.issue(.inconsistent, "courseId")
        }
        return "action=gettasklist&cid=\(courseID)&classid=\(group)&uid=\(user)"
    }
    static func fetch(using session: URLSession) async throws -> [Self] {
        let index = endpoint("/ajax/authCourse.aspx?action=gmc&nocache=\(Double.random(in: 0..<1))")
        let data = try await read(index, from: home, using: session)
        let courses = try WUSTOperation.weLearnTasks.required(json(data), "clist", as: [Row].self)
        var active: [(Int, String)] = []
        var seen: [Int: String] = [:]
        let op = WUSTOperation.weLearnTasks
        for course in courses {
            guard let count = int(course["taskcount"]) else {
                throw op.badField(course["taskcount"], "clist.taskcount", expected: String.self)
            }
            guard count >= 0 else { throw op.issue(.inconsistent, "clist.taskcount") }
            guard count > 0 else { continue }
            guard let cid = int(course["cid"]) else { throw op.badField(course["cid"], "clist.cid", expected: String.self) }
            guard cid > 0 else { throw op.issue(.inconsistent, "clist.cid") }
            guard let name = course["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw op.badField(course["name"], "clist.name", expected: String.self)
            }
            if let prior = seen[cid] {
                guard name == prior else { throw op.issue(.inconsistent, "clist.cid") }
                continue
            }
            seen[cid] = name
            active.append((cid, name))
        }
        var pending: [String: Self] = [:]
        try await withThrowingTaskGroup(of: [Self].self) { group in
            var inFlight = 0
            for (cid, name) in active {
                if inFlight == 3, let tasks = try await group.next() {
                    for task in tasks { pending[task.id] = task }
                    inFlight -= 1
                }
                try Task.checkCancellation()
                group.addTask { try await fetchCourse(cid, name: name, using: session) }
                inFlight += 1
            }
            for try await tasks in group {
                for task in tasks { pending[task.id] = task }
            }
        }
        try Task.checkCancellation()
        return pending.values.sorted {
            let left = $0.deadline ?? .distantFuture, right = $1.deadline ?? .distantFuture
            return left == right ? $0.id < $1.id : left < right
        }
    }
    private static func fetchCourse(_ cid: Int, name: String, using session: URLSession) async throws -> [Self] {
        var tasks: [Self] = []
        let detail = endpoint("/student/course_info.aspx?cid=\(cid)")
        let html = try await read(detail, from: home, using: session)
        guard let text = String(data: html, encoding: .utf8) else { throw WUSTOperation.weLearnTasks.issue(.format, "html") }
        let params = try taskParameters(text, courseID: cid)
        var offset = 0
        var previous = Set<Data>()
        var expected: Int?
        while true {
            let url = endpoint(
                "/ajax/task.aspx?\(params)&s=20&pi=\(offset / 20)&nocache=\(Double.random(in: 0..<1))"
            )
            let response = try await read(url, from: detail, using: session)
            let page = try json(response)
            let rows = try WUSTOperation.weLearnTasks.required(page, "list", as: [Row].self)
            guard let total = int(page["count"]) else {
                throw WUSTOperation.weLearnTasks.badField(page["count"], "count", expected: String.self)
            }
            guard total >= 0 else { throw WUSTOperation.weLearnTasks.issue(.inconsistent, "count") }
            guard (expected ?? total) == total, rows.count <= total - offset else { throw WeLearnTaskError.incompleteList }
            expected = total
            guard previous.insert(response).inserted else { throw WeLearnTaskError.incompleteList }
            for row in rows {
                guard let status = row["Status"] as? String else { throw WUSTOperation.weLearnTasks.badField(row["Status"], "list.Status", expected: String.self) }
                let trimmedStatus = status.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedStatus.isEmpty else { throw WUSTOperation.weLearnTasks.issue(.format, "list.Status") }
                guard trimmedStatus == "未完成" else { continue }
                tasks.append(try parse(row, cid: cid, name: name))
            }
            offset += rows.count
            if offset >= total { break }
            guard rows.count == 20, offset < 10_000 else { throw WeLearnTaskError.incompleteList }
        }
        return tasks
    }
    static func parse(_ row: [String: Any], cid: Int, name: String) throws -> Self {
        let action = (row["TaskHref"] as? String ?? "") + " " + (row["TaskAction"] as? String ?? "")
        let pattern = #"(?<=\()[0-9]+(?=\))|(?<=taskid=)[0-9]+"#
        let actionID = action.range(of: pattern, options: [.regularExpression, .caseInsensitive])
            .flatMap { Int(action[$0]) }
        var explicitID: Int?
        for key in ["TaskID", "TaskId"] {
            guard let raw = row[key] else { continue }
            guard let id = int(raw) else { throw WUSTOperation.weLearnTasks.badField(raw, "list.TaskID", expected: String.self) }
            guard explicitID == nil || explicitID == id else { throw WUSTOperation.weLearnTasks.issue(.inconsistent, "list.TaskID") }
            explicitID = id
        }
        let op = WUSTOperation.weLearnTasks
        guard let tid = explicitID ?? actionID else { throw op.issue(.missing, "list.TaskID") }
        guard tid > 0 else { throw op.issue(.inconsistent, "list.TaskID") }
        guard let title = row["TaskName"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw op.badField(row["TaskName"], "list.TaskName", expected: String.self)
        }
        guard let kind = row["TaskTypeName"] as? String else {
            throw op.badField(row["TaskTypeName"], "list.TaskTypeName", expected: String.self)
        }
        let deadline = try deadlineDate(row["EndDateStr"])
        return Self(courseID: String(cid), courseName: name, taskID: String(tid),
                    title: title, kind: kind, deadline: deadline)
    }

    private static func deadlineDate(_ value: Any?) throws -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        let raw: String
        if let text = value as? String {
            raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return nil }
        } else if let epoch = int(value) {
            raw = String(epoch)
        } else { throw WUSTOperation.weLearnTasks.issue(.type, "list.EndDateStr") }
        if let date = JSONScalar.timestamp(raw) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = raw.filter { $0 == ":" }.count == 2 ? "yyyy/M/d HH:mm:ss" : "yyyy/M/d HH:mm"
        guard let date = formatter.date(from: raw.replacingOccurrences(of: "-", with: "/")) else {
            throw WUSTOperation.weLearnTasks.issue(.format, "list.EndDateStr")
        }
        return date
    }
}
