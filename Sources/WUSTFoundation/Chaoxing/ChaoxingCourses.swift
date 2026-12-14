import Foundation
import SwiftSoup

extension WUSTLoginClient {
    public func fetchChaoxingCourseTasks(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws -> ChaoxingCourseTasks {
        try await siteRead(.chaoxing, renew: renewSession) { try await $0.fetchChaoxingCourseTasks() }
    }

    public func fetchChaoxingCourseTasks() async throws -> ChaoxingCourseTasks {
        try await withSiteSession { session in
            try await ChaoxingCourses(session: session).fetch()
        }
    }
}

struct ChaoxingCourses {
    static let one = "https://mooc1.chaoxing.com"
    static let two = "https://mooc2-ans.chaoxing.com"
    static let hosts = Set([one, two].compactMap { URL(string: $0)?.host })
    static let middle = one + "/visit/stucoursemiddle"
    static let home = two + "/mooc2-ans/mycourse/stu"
    static let student = two + "/mooc2-ans-vue/fanyav3/stu"
    static let exam = one + "/mooc-ans/mooc2/exam/task"
    static let examList = one + "/exam-ans/mooc2/exam/task"
    let session: URLSession

    static func matches(_ url: URL, base: String) -> Bool {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        parts.query = nil
        parts.fragment = nil
        return parts.string == base
    }

    private func read(_ url: URL, form: String? = nil) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if let form {
            request.httpMethod = "POST"
            request.httpBody = Data(form.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.two + "/visit/interaction", forHTTPHeaderField: "Referer")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        let (data, response) = try await session.data(for: request, delegate: CourseRedirects())
        guard let http = response as? HTTPURLResponse else { throw ChaoxingInboxError.invalidResponse }
        if http.statusCode == 401 || (300..<400).contains(http.statusCode) &&
            (http.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:))?.host == "passport2.chaoxing.com") {
            throw ChaoxingInboxError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw ChaoxingInboxError.unexpectedStatusCode(http.statusCode) }
        return (data, http)
    }

    func fetch() async throws -> ChaoxingCourseTasks {
        do {
            return try await load()
        } catch ChaoxingInboxError.authenticationRequired {
            _ = try await ChaoxingInbox().send(URLRequest(url: ChaoxingInbox.entry), using: session)
            return try await load()
        }
    }

    private func load() async throws -> ChaoxingCourseTasks {
        let directory = URL(string: Self.two + "/mooc2-ans/visit/courselistdata")!
        let form = "courseType=1&courseFolderId=0&query=&pageHeader=-1&single=0&superstarClass=0&isFirefly=0"
        let data = try await read(directory, form: form).0
        let courses = try ChaoxingCourse.parse(String(decoding: data, as: UTF8.self))
        return try await Self.collect(courses) { course, icon in
            let query = "?courseId=\(course.course)&classId=\(course.clazz)"
            switch icon {
            case .homework:
                return try await homework(course)
            case .exam:
                let url = URL(string: Self.exam + query)!
                return (try course.tasks(await read(url).0, icon: icon), false)
            case .aiPractice:
                let url = URL(string: Self.two + "/mooc2-ans/fanya3/s/activityList?courseId=\(course.course)&clazzId=\(course.clazz)&cpi=\(course.cpi)")!
                return (try course.tasks(await read(url).0, icon: icon), false)
            }
        }
    }

    // Keep each class and source in its own slot. A retry replaces a partial
    // snapshot instead of appending duplicate tasks or mixing same-named classes.
    static func collect(
        _ courses: [ChaoxingCourse],
        load: (ChaoxingCourse, ChaoxingCourseTask.Icon) async throws -> (tasks: [ChaoxingCourseTask], incomplete: Bool)
    ) async throws -> ChaoxingCourseTasks {
        let lists = courses.flatMap { course in ChaoxingCourseTask.Icon.allCases.map { (course, $0) } }
        var rows = Array(repeating: [ChaoxingCourseTask](), count: lists.count)
        var missing: [Int: ChaoxingCourseTasks.MissingList] = [:]
        var pending = Array(lists.indices)
        for pass in 0...1 {
            var retry: [Int] = []
            for index in pending {
                try Task.checkCancellation()
                let (course, icon) = lists[index]
                do {
                    let page = try await load(course, icon)
                    if !page.incomplete || page.tasks.count >= rows[index].count {
                        rows[index] = page.tasks
                    }
                    if page.incomplete {
                        missing[index] = .init(courseName: course.name, icon: icon)
                        retry.append(index)
                    } else {
                        missing[index] = nil
                    }
                } catch ChaoxingInboxError.authenticationRequired {
                    throw ChaoxingInboxError.authenticationRequired
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    missing[index] = .init(courseName: course.name, icon: icon)
                    if shouldRetry(error) { retry.append(index) }
                }
            }
            guard pass == 0, !retry.isEmpty else { break }
            try await Task.sleep(nanoseconds: 600_000_000)
            pending = retry
        }
        try Task.checkCancellation()
        return ChaoxingCourseTasks(rows.flatMap { $0 }, missing: lists.indices.compactMap { missing[$0] })
    }

    private static func shouldRetry(_ error: Error) -> Bool {
        switch error {
        case let error as URLError:
            return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                    .dnsLookupFailed, .notConnectedToInternet, .badServerResponse].contains(error.code)
        case ChaoxingInboxError.unexpectedStatusCode(let status):
            return [408, 500, 502, 503, 504].contains(status)
        case ChaoxingInboxError.invalidResponse:
            return true
        default:
            return (error as? CocoaError)?.code == .propertyListReadCorrupt
        }
    }

    private func homework(_ course: ChaoxingCourse) async throws -> (tasks: [ChaoxingCourseTask], incomplete: Bool) {
        let (entry, response) = try await read(course.entry)
        guard let url = response.url else { throw ChaoxingInboxError.invalidResponse }
        let page: Data
        if Self.matches(url, base: Self.home) {
            page = entry
        } else {
            guard Self.matches(url, base: Self.student),
                  let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
                throw ChaoxingInboxError.invalidResponse
            }
            var legacy = URLComponents(string: Self.home)!
            legacy.queryItems = query.filter { !["v", "pageHeader"].contains($0.name) } + [
                .init(name: "courseid", value: course.course), .init(name: "clazzid", value: course.clazz),
                .init(name: "v", value: "2"), .init(name: "pageHeader", value: "8"),
                .init(name: "hideHead", value: "0"), .init(name: "forceMooc2", value: "true")
            ]
            guard let target = legacy.url else { throw ChaoxingInboxError.invalidResponse }
            page = try await read(target).0
        }
        let list = try Self.workURL(String(decoding: page, as: UTF8.self), course: course)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        func loadPage(_ url: URL) async throws -> ChaoxingCourse.HomeworkPage {
            let (data, http) = try await read(url)
            let date = http.value(forHTTPHeaderField: "Date").flatMap(formatter.date(from:)) ?? Date()
            return try course.homework(String(decoding: data, as: UTF8.self), reference: date)
        }

        return try await Self.homeworkPages(list, loadPage: loadPage)
    }

    static func homeworkPages(
        _ list: URL, loadPage: (URL) async throws -> ChaoxingCourse.HomeworkPage
    ) async throws -> (tasks: [ChaoxingCourseTask], incomplete: Bool) {
        let first = try await loadPage(list)
        var tasks = first.tasks
        var rows = first.rows
        var incomplete = first.incomplete
        let pages = first.pages ?? 1
        if pages == 0 && rows == 0 && first.total == 0 { return (tasks, incomplete) }
        guard (first.number ?? 1) == 1, pages > 0 else { return (tasks, true) }
        if pages > 1 {
            guard let total = first.total, pages <= total, first.rows > 0 else { return (tasks, true) }
            var next = first.next
            for index in 2...pages {
                do {
                    guard let url = next else { return (tasks, true) }
                    let page = try await loadPage(url)
                    next = page.next
                    guard page.number == index, page.pages == pages, page.rows > 0,
                          page.total == total, page.rows <= total - rows else { return (tasks, true) }
                    tasks += page.tasks
                    rows += page.rows
                    incomplete = incomplete || page.incomplete
                } catch ChaoxingInboxError.authenticationRequired {
                    throw ChaoxingInboxError.authenticationRequired
                } catch {
                    try Task.checkCancellation()
                    return (tasks, true)
                }
            }
        }
        return (tasks, incomplete || (first.total.map { $0 != rows } ?? false))
    }

    static func workURL(_ html: String, course: ChaoxingCourse) throws -> URL {
        let doc = try SwiftSoup.parse(html)
        func value(_ id: String) throws -> String {
            guard let text = try doc.getElementById(id)?.val(), !text.isEmpty else {
                throw ChaoxingInboxError.invalidResponse
            }
            return text
        }
        var link = URLComponents(string: one + "/mooc2/work/list")!
        link.queryItems = [
            .init(name: "courseId", value: course.course), .init(name: "classId", value: course.clazz),
            .init(name: "cpi", value: course.cpi), .init(name: "ut", value: "s"),
            .init(name: "t", value: try value("t")), .init(name: "stuenc", value: try value("enc")),
            .init(name: "enc", value: try value("workEnc"))
        ]
        guard let url = link.url else { throw ChaoxingInboxError.invalidResponse }
        return url
    }
}

private final class CourseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let origin = task.originalRequest?.url, let url = request.url else { return completionHandler(nil) }
        let routes = [(ChaoxingCourses.middle, ChaoxingCourses.student),
                      (ChaoxingCourses.middle, ChaoxingCourses.home),
                      (ChaoxingCourses.exam, ChaoxingCourses.examList)]
        let allowed = routes.contains { ChaoxingCourses.matches(origin, base: $0.0) && ChaoxingCourses.matches(url, base: $0.1) }
        completionHandler(allowed ? request : nil)
    }
}
