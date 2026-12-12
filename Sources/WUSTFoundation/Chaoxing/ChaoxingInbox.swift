import Foundation

public enum ChaoxingInboxError: Error, Equatable {
    case authenticationRequired
    case unexpectedStatusCode(Int)
    case invalidResponse
    case rejected
}

extension WUSTLoginClient {
    /// Reads only the inbox list. Unknown deadlines are retained.
    public func fetchChaoxingAssignmentNotices() async throws -> [ChaoxingAssignmentNotice] {
        try await withSiteSession { session in
            try await ChaoxingInbox().fetch(using: session)
        }
    }
}

struct ChaoxingInbox {
    private static let entry = URL(string: "https://fysso.chaoxing.com/cassso/whkjdx")!
    private static let list = URL(string: "https://notice.chaoxing.com/pc/notice/getNoticeList")!

    static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value.isEmpty ? nil : value }
        return (value as? NSNumber)?.stringValue
    }

    func fetch(using session: URLSession) async throws -> [ChaoxingAssignmentNotice] {
        var cursor = ""
        var cursors = Set<String>()
        var ids = Set<String>()
        var results = [ChaoxingAssignmentNotice]()
        var attemptedSSO = false
        while true {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try await requestPage(cursor, using: session)
            } catch ChaoxingInboxError.authenticationRequired where !attemptedSSO {
                attemptedSSO = true
                _ = try await send(URLRequest(url: Self.entry), using: session)
                continue
            }
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let status = Self.string(json["status"]) else { throw ChaoxingInboxError.invalidResponse }
            guard ["1", "true"].contains(status) else { throw ChaoxingInboxError.rejected }
            guard let page = json["notices"] as? [String: Any],
                  let rows = page["list"] as? [[String: Any]] else { throw ChaoxingInboxError.invalidResponse }
            for row in rows {
                guard let notice = try ChaoxingAssignmentNotice(row: row) else { continue }
                if let id = notice.noticeID, !ids.insert(id).inserted { continue }
                results.append(notice)
            }
            if rows.isEmpty || ["1", "true"].contains(Self.string(page["lastPage"]) ?? "") { break }
            guard let next = Self.string(page["lastGetId"]), cursors.insert(next).inserted else {
                throw ChaoxingInboxError.invalidResponse
            }
            cursor = next
        }
        let now = Date()
        return results.filter { !$0.isExpired(at: now) }
    }

    private func requestPage(_ cursor: String, using session: URLSession) async throws -> Data {
        var request = URLRequest(url: Self.list, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("https://notice.chaoxing.com/pc/notice/myNotice", forHTTPHeaderField: "Referer")
        let value = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("type=0&notice_type=0&lastValue=\(value)&sort=0&folderUUID=&kw=&startTime=&endTime=&gKw=&gName=&year=&tag=&fidsCode=&filterSenderPuids=&filterTags=".utf8)
        return try await send(request, using: session)
    }

    private func send(_ request: URLRequest, using session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request, delegate: InboxRedirects())
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            throw ChaoxingInboxError.invalidResponse
        }
        if [301, 302, 303, 307, 308, 401].contains(http.statusCode)
            || url.host == "auth.wust.edu.cn" || url.host == "passport2.chaoxing.com" {
            throw ChaoxingInboxError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw ChaoxingInboxError.unexpectedStatusCode(http.statusCode) }
        return data
    }
}

private final class InboxRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host,
              host == "auth.wust.edu.cn" || host.hasSuffix(".chaoxing.com") else { return completionHandler(nil) }
        if task.originalRequest?.url?.host == "notice.chaoxing.com" && host != "notice.chaoxing.com" {
            return completionHandler(nil)
        }
        completionHandler(request)
    }
}
