import Foundation
struct ZHSFlippedLists {
    typealias Kind = ZhihuishuCourseTask.Kind
    private enum Endpoint {
        static let work = URL(string: "https://hiexam-server.zhihuishu.com/zhsathome/homeworkUser/List")!
        static let exam = URL(string: "https://hike-examstu.zhihuishu.com/zhsathome/examStu/List")!
    }
    let session: URLSession
    func read(_ course: ZhihuishuCourse, kind: Kind) async throws -> [ZhihuishuCourseTask] {
        let endpoint = kind == .assignment ? Endpoint.work : Endpoint.exam
        guard course.kind == .flipped,
              let cookie = session.configuration.httpCookieStorage?.cookies(for: endpoint)?.first(where: { $0.name == "CASLOGC" }),
              let raw = cookie.value.removingPercentEncoding,
              let user = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let uuid = user["uuid"] as? String, !uuid.isEmpty,
              let userID = ZHSListPage.string(user["userId"]), !userID.isEmpty else { throw ZhihuishuListFailure.unavailable }
        return try await Self.pages(course, kind: kind, userID: userID) { index in
            var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            parts.queryItems = [
                .init(name: "courseId", value: course.courseID), .init(name: "pageIndex", value: String(index)),
                .init(name: "pageSize", value: "20"), .init(name: "completeTab", value: "0"),
                .init(name: "uuid", value: uuid),
                .init(name: "dateFormate", value: String(Int64(Date().timeIntervalSince1970 * 1000)))
            ]
            guard let url = parts.url else { throw ZhihuishuListFailure.invalidCourse }
            var request = ZhihuishuSchoolSession.request(url)
            request.setValue("https://wenda.zhihuishu.com", forHTTPHeaderField: "Origin")
            request.setValue("https://wenda.zhihuishu.com/", forHTTPHeaderField: "Referer")
            let (data, _) = try await HTTPTransport().bounded(request, limit: 4 * 1024 * 1024, using: session,
                                                             delegate: ZHSListRedirectPolicy()) { response in
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url == url else { throw ZhihuishuListFailure.http }
            }
            return data
        }
    }
    static func pages(_ course: ZhihuishuCourse, kind: Kind, userID: String,
                      load: (Int) async throws -> Data) async throws -> [ZhihuishuCourseTask] {
        var tasks: [ZhihuishuCourseTask] = []
        var seen = Set<String>()
        var expected: Int?
        for index in 1...500 {
            try Task.checkCancellation()
            let data = try await load(index)
            try Task.checkCancellation()
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  ZHSListPage.string(root["status"]) == "200", let rt = root["rt"] as? [String: Any],
                  let rows = rt["list"] as? [[String: Any]] else { throw ZhihuishuListFailure.structure }
            guard let returnedID = ZHSListPage.string(rt["userId"]) else { throw ZhihuishuListFailure.structure }
            guard returnedID == userID else { throw ZhihuishuLoginError.additionalVerificationRequired }
            let total = rt["rowCount"] is NSNull && rows.isEmpty ? 0 : ZHSListPage.string(rt["rowCount"]).flatMap(Int.init)
            guard let total, total >= 0, expected == nil || expected == total else { throw ZhihuishuListFailure.invalidTotal }
            expected = total
            let previous = seen.count
            for item in rows {
                let row = ZHSListPage.Row(id: ZHSListPage.string(item["homeworkId"]), name: item["title"] as? String,
                    course: try ZHSListPage.optionalText(item["courseId"], failure: .courseMismatch), recruit: nil, start: try ZHSListPage.optionalText(item["startTime"], failure: .invalidDate),
                    end: try ZHSListPage.optionalText(item["endTime"], failure: .invalidDate), status: try ZHSListPage.optionalInteger(item["status"]), duration: try ZHSListPage.optionalInteger(item["examDuration"]),
                    closed: try ZHSListPage.optionalInteger(item["isEndSubmit"], flag: true), ended: try ZHSListPage.optionalInteger(item["examDateStatus"]), late: try ZHSListPage.optionalInteger(item["isHomeworkDelay"], flag: true))
                guard let id = row.id, !id.isEmpty else { throw ZhihuishuListFailure.missingID }
                if seen.insert(id).inserted, let task = try row.task(in: course, kind: kind) { tasks.append(task) }
            }
            guard seen.count <= total else { throw ZhihuishuListFailure.invalidTotal }
            if seen.count == total { return tasks }
            guard seen.count > previous else { throw ZhihuishuListFailure.noProgress }
        }
        throw ZhihuishuListFailure.invalidTotal
    }
}
final class ZHSListRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
