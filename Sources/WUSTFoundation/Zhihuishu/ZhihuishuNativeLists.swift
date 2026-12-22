import Foundation

struct ZHSNativeLists {
    enum Endpoint: Sendable {
        case shared, flipped, homework, exam
        var directory: Bool { self == .shared || self == .flipped }
        var url: URL {
            switch self {
            case .shared: URL(string: "https://onlineservice-api.zhihuishu.com/gateway/t/v1/student/course/share/queryShareCourseInfo")!
            case .flipped: URL(string: "https://hike-teaching-api.zhihuishu.com/gateway/t/v1/student/online/course/getCourseList")!
            case .homework: URL(string: "https://studentexam-api.zhihuishu.com/studentExam/gateway/t/v1/student/getStudentHomework")!
            case .exam: URL(string: "https://taurusexam-api.zhihuishu.com/taurusExam/gateway/t/v1/student/getStudentFinalExam")!
            }
        }

        func request(encoded: String) -> URLRequest {
            let origin = directory ? "https://onlineweb.zhihuishu.com" : "https://onlineexamh5new.zhihuishu.com"
            var form = URLComponents()
            var items = [URLQueryItem(name: "secretStr", value: encoded)]
            if directory { items.append(.init(name: "date", value: String(Int64(Date().timeIntervalSince1970 * 1000)))) }
            form.queryItems = items
            let body = form.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B")
            var request = ZhihuishuSchoolSession.request(url)
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(origin + "/", forHTTPHeaderField: "Referer")
            if self == .flipped {
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                parts.percentEncodedQuery = body
                request.url = parts.url
            } else {
                request.httpMethod = "POST"
                request.httpBody = Data(body.utf8)
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
            return request
        }
    }

    typealias Load = @Sendable (Endpoint, [String: Int]) async throws -> Data
    let load: Load

    static func client(session: URLSession, encoder: ZHSListEncoder) -> Self {
        Self { endpoint, parameters in
            let encoded = try await encoder.encode(parameters, service: endpoint.directory ? .directory : .shared)
            let request = endpoint.request(encoded: encoded)
            return try await endpoint.fetch(request) { request, limit in
                let (data, response) = try await HTTPTransport().bounded(request, limit: limit, using: session,
                                                                        delegate: ZHSListRedirectPolicy())
                guard let http = response as? HTTPURLResponse, http.url == request.url else {
                    throw ZhihuishuListFailure.http
                }
                return (data, http)
            }
        }
    }

    private typealias Object = [String: Any]
    private func response(_ endpoint: Endpoint, _ parameters: [String: Int]) async throws -> Object {
        try Task.checkCancellation()
        let data = try await load(endpoint, parameters)
        try Task.checkCancellation()
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              ZHSListPage.string(root[endpoint == .shared ? "code" : "status"]) == "200" else {
            throw ZhihuishuListFailure.rejected
        }
        return root
    }

    func directory(_ kind: ZhihuishuCourse.Kind) async throws -> [ZhihuishuCourse] {
        let shared = kind == .shared
        var courses: [ZhihuishuCourse] = []
        var seen = Set<String>()
        var expected: Int?
        for page in 1...500 {
            let params = shared ? ["status": 0, "pageNo": page, "pageSize": 5] : ["pageNum": page, "pageSize": 5]
            let root = try await response(shared ? .shared : .flipped, params)
            guard let body = root[shared ? "result" : "rt"] as? Object,
                  let rows = body[shared ? "courseOpenDtos" : "pageList"] as? [Object],
                  let total = ZHSListPage.string(body["totalCount"]).flatMap(Int.init),
                  total >= 0, expected == nil || expected == total else { throw ZhihuishuListFailure.invalidTotal }
            expected = total
            let previous = seen.count
            for item in rows {
                let row = ZHSListPage.Row(id: nil, name: item["courseName"] as? String,
                    course: ZHSListPage.string(item["courseId"]), recruit: ZHSListPage.string(item["recruitId"]),
                    start: nil, end: nil, status: nil, duration: nil, closed: nil, ended: nil, late: nil)
                let course = try row.directoryEntry(kind)
                if seen.insert(course.recruitID ?? course.courseID).inserted { courses.append(course) }
            }
            guard courses.count <= total else { throw ZhihuishuListFailure.invalidTotal }
            if courses.count == total { return courses }
            guard seen.count > previous else { throw ZhihuishuListFailure.noProgress }
        }
        throw ZhihuishuListFailure.invalidTotal
    }

    func pending(_ course: ZhihuishuCourse, kind: ZhihuishuCourseTask.Kind) async throws -> [ZhihuishuCourseTask] {
        guard course.kind == .shared, let courseID = Int(course.courseID),
              let batch = course.recruitID.flatMap(Int.init) else { throw ZhihuishuListFailure.invalidCourse }
        var params = ["courseId": courseID, "recruitId": batch, "flag": 1]
        let homework = kind == .assignment
        var tasks: [ZhihuishuCourseTask] = []
        var seen = Set<String>()
        var cursor = 0
        var visited = Set<Int>()
        for _ in 0..<500 {
            if homework {
                guard visited.insert(cursor).inserted else { throw ZhihuishuListFailure.repeatedCursor }
                params["pageNum"] = cursor
                params["pageSize"] = 100
            }
            let root = try await response(homework ? .homework : .exam, params)
            if let code = ZHSListPage.string(root["code"]).flatMap(Int.init), code < 0 { throw ZhihuishuListFailure.rejected }
            let rows: [Object]
            if homework {
                guard let body = root["rt"] as? Object,
                      let next = ZHSListPage.string(body["next"]).flatMap(Int.init), next >= -1 else {
                    throw ZhihuishuListFailure.missingCursor
                }
                cursor = next
                if let list = body["studentHomeworkList"] as? [Object] { rows = list }
                else if body.count == 1 && next == -1 { rows = [] }
                else { throw ZhihuishuListFailure.structure }
            } else if let list = root["rt"] as? [Object] { rows = list }
            else if let empty = root["rt"] as? Object, empty.isEmpty { rows = [] }
            else { throw ZhihuishuListFailure.structure }
            let previous = seen.count
            for item in rows {
                if let recruit = ZHSListPage.string(item["recruitId"]), recruit != course.recruitID {
                    throw ZhihuishuListFailure.courseMismatch
                }
                let row = ZHSListPage.Row(id: ZHSListPage.string(item["id"]) ?? ZHSListPage.string(item["examId"]),
                    name: item["examName"] as? String, course: ZHSListPage.string(item["courseId"]), recruit: nil,
                    start: ZHSListPage.string(item["startTime"]), end: ZHSListPage.string(item["endDate"]),
                    status: nil, duration: ZHSListPage.string(item["limitTime"]).flatMap(Int.init),
                    closed: nil, ended: nil, late: nil)
                if let task = try row.task(in: course, kind: kind), seen.insert(task.id).inserted { tasks.append(task) }
            }
            if !homework || cursor == -1 { return tasks }
            guard seen.count > previous else { throw ZhihuishuListFailure.noProgress }
        }
        throw ZhihuishuListFailure.invalidTotal
    }
}

extension ZHSNativeLists.Endpoint {
    /// A shared list can require its own CAS session even when isLogin succeeds.
    /// Never forward the form to passport or follow arbitrary Location headers.
    func fetch(_ request: URLRequest,
               send: (URLRequest, Int) async throws -> (Data, HTTPURLResponse)) async throws -> Data {
        let limit = 4 * 1024 * 1024
        let (data, response) = try await send(request, limit)
        if response.statusCode == 200 { return data }
        guard !directory, request.url == url, request.httpMethod == "POST" else {
            throw ZhihuishuListFailure.http
        }

        func redirect(_ response: HTTPURLResponse) throws -> URL {
            guard response.statusCode == 302, let raw = response.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: raw), target.scheme == "https", target.user == nil,
                  target.password == nil, target.port == nil, target.fragment == nil else {
                throw ZhihuishuListFailure.http
            }
            return target
        }
        func step(_ target: URL) async throws -> URL {
            try Task.checkCancellation()
            // URLSession inserts "/" when requesting a host-only passport URL.
            // Normalize before sending so the exact response URL check still applies.
            let destination = target.path.isEmpty ? target.appendingPathComponent("") : target
            let (_, reply) = try await send(ZhihuishuSchoolSession.request(destination), 64 * 1024)
            return try redirect(reply)
        }
        func passport(_ target: URL, paths: [String]) -> Bool {
            guard let parts = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return false }
            return parts.host == "passport.zhihuishu.com" && paths.contains(parts.percentEncodedPath)
                && parts.queryItems == [URLQueryItem(name: "service", value: url.absoluteString)]
        }

        var target = try redirect(response)
        guard passport(target, paths: ["", "/", "/login"]) else { throw ZhihuishuListFailure.blockedPassport }
        if target.path != "/login" {
            target = try await step(target)
            guard passport(target, paths: ["/login"]) else { throw ZhihuishuListFailure.blockedPassport }
        }
        let callback = try await step(target)
        guard var parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.count == 1, items[0].name == "ticket",
              let ticket = items[0].value, !ticket.isEmpty else { throw ZhihuishuListFailure.blockedReturn }
        parts.query = nil
        guard parts.url == url, try await step(callback) == url else { throw ZhihuishuListFailure.blockedReturn }

        // This read-only POST is replayed once, after the service sets its cookie.
        try Task.checkCancellation()
        let (result, final) = try await send(request, limit)
        guard final.statusCode == 200 else { throw ZhihuishuListFailure.http }
        return result
    }
}
