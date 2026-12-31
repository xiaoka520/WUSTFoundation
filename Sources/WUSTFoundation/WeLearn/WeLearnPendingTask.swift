import Foundation
public struct WeLearnPendingTask: Sendable, Identifiable, Equatable {
    public let courseID: String
    public let courseName: String
    public let taskID: String
    public let title: String
    public let kind: String
    public let deadline: Date?
    public var id: String { "\(courseID):\(taskID)" }
}
public enum WeLearnTaskError: LocalizedError, Sendable, Equatable {
    case invalidResponse, rejected(Int), incompleteList
    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "无法解析 WE Learn 课程或任务。"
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
        if let value = value as? String { return Int(value) }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return value as? Int
    }
    private static func read(_ url: URL, from referer: URL, using session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        var req = URLRequest(url: url)
        req.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        if url.path.hasPrefix("/ajax/") {
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        let (data, response) = try await HTTPTransport().bounded(req, limit: 4_000_000, using: session)
        guard let http = response as? HTTPURLResponse else { throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse) }
        if WeLearnClient.requiresLogin(http) { throw WeLearnLoginError.sessionNotConfirmed }
        switch http.statusCode {
        case 200:
            try ParsingDiagnostics.inspectPage(data)
            if url.path.hasPrefix("/ajax/"), ParsingDiagnostics.shape(data) == .html {
                throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse)
            }
            return data
        default: throw WeLearnLoginError.httpStatus(http.statusCode)
        }
    }
    private static func json(_ data: Data) throws -> Row {
        let obj = try ParsingDiagnostics.object(data, fallback: WeLearnTaskError.invalidResponse)
        guard let code = int(obj["ret"]) else {
            throw ParsingDiagnostics.fieldFailure(obj["ret"], fallback: WeLearnTaskError.invalidResponse)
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
            throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse)
        }
        return "action=gettasklist&cid=\(courseID)&classid=\(group)&uid=\(user)"
    }
    static func fetch(using session: URLSession) async throws -> [Self] {
        let index = endpoint("/ajax/authCourse.aspx?action=gmc&nocache=\(Double.random(in: 0..<1))")
        let data = try await read(index, from: home, using: session)
        guard let courses = try json(data)["clist"] as? [Row] else { throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse) }
        var active: [(Int, String)] = []
        var seen = Set<Int>()
        for course in courses {
            guard let count = int(course["taskcount"]), count >= 0 else { throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse) }
            guard count > 0 else { continue }
            guard let cid = int(course["cid"]), cid > 0,
                  let name = course["name"] as? String, !name.isEmpty else { throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse) }
            guard seen.insert(cid).inserted else { continue }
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
        let params = try taskParameters(String(decoding: html, as: UTF8.self), courseID: cid)
        var offset = 0
        var previous = Set<Data>()
        var expected: Int?
        while true {
            let url = endpoint(
                "/ajax/task.aspx?\(params)&s=20&pi=\(offset / 20)&nocache=\(Double.random(in: 0..<1))"
            )
            let response = try await read(url, from: detail, using: session)
            let page = try json(response)
            guard let rows = page["list"] as? [Row], let total = int(page["count"]), total >= 0 else {
                throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse)
            }
            guard (expected ?? total) == total, rows.count <= total - offset else { throw WeLearnTaskError.incompleteList }
            expected = total
            guard previous.insert(response).inserted else { throw WeLearnTaskError.incompleteList }
            for row in rows {
                guard let status = row["Status"] as? String else { throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse) }
                guard status.trimmingCharacters(in: .whitespacesAndNewlines) == "未完成" else { continue }
                tasks.append(try parse(row, cid: cid, name: name))
            }
            offset += rows.count
            if offset >= total { break }
            guard rows.count == 20, offset < 10_000 else { throw WeLearnTaskError.incompleteList }
        }
        return tasks
    }
    private static func parse(_ row: Row, cid: Int, name: String) throws -> Self {
        let action = (row["TaskHref"] as? String ?? "") + " " + (row["TaskAction"] as? String ?? "")
        let pattern = #"(?<=\()[0-9]+(?=\))|(?<=taskid=)[0-9]+"#
        let actionID = action.range(of: pattern, options: [.regularExpression, .caseInsensitive])
            .flatMap { Int(action[$0]) }
        guard let tid = int(row["TaskID"] ?? row["TaskId"]) ?? actionID, tid > 0,
              let title = row["TaskName"] as? String, !title.isEmpty,
              let kind = row["TaskTypeName"] as? String else { throw ParsingDiagnostics.located(WeLearnTaskError.invalidResponse) }
        let raw = (row["EndDateStr"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = raw.filter { $0 == ":" }.count == 2 ? "yyyy/M/d HH:mm:ss" : "yyyy/M/d HH:mm"
        let deadline = formatter.date(from: raw.replacingOccurrences(of: "-", with: "/"))
        return Self(courseID: String(cid), courseName: name, taskID: String(tid),
                    title: title, kind: kind, deadline: deadline)
    }
}
