#if canImport(WebKit)
import Foundation
import WebKit
import OSLog

extension ZhihuishuClient {
    /// Reads the two enrolled course directories and their pending work and exams.
    public func fetchCourseTasks() async throws -> ZhihuishuCourseTasks {
        try await withAuthenticatedSession { session in
            try await ZHSCourseReader().read(using: session)
        }
    }
}

@MainActor
private final class ZHSCourseReader: NSObject, WKUIDelegate, WKNavigationDelegate {
    typealias Page = ZHSCoursePage
    private let store = WKWebsiteDataStore.nonPersistent()
    private var sharedURL: URL?
    private weak var sharedView: WKWebView?
    private var sharedDestination: URL?
    private var loginHops = 0
    private var blocked: ListFailure?
    private let logger = Logger(subsystem: "WUSTFoundation", category: "ZhihuishuCourses")
    private enum Stage: String {
        case directory, sharedMenu, sharedDestination, pendingTab, examTab, response, decode, row, pagination
    }
    private enum ListFailure: String, Error { case http, rejected, structure, invalid, blockedNavigation, blockedService, blockedPassport, blockedReturn, unexpectedTab, noListPage, noListResponse }
    private var stage = Stage.directory
    private var pageNumber = 1

    // No URLs, response values, course names or raw error descriptions.
    private func report(_ key: Page.List, _ error: Error) {
        let reason: String
        switch error {
        case let failure as ListFailure: reason = failure.rawValue
        case ZhihuishuCourseError.timedOut: reason = "timeout"
        case ZhihuishuCourseError.invalidList: reason = "invalidList"
        case is DecodingError: reason = "decoding"
        case let failure as WKError: reason = "webkit-\(failure.code.rawValue)"
        default: reason = "other"
        }
        logger.notice("Zhihuishu list=\(key.rawValue, privacy: .public) stage=\(self.stage.rawValue, privacy: .public) page=\(self.pageNumber, privacy: .public) reason=\(reason, privacy: .public) loginHops=\(self.loginHops, privacy: .public)")
    }

    func read(using session: URLSession) async throws -> ZhihuishuCourseTasks {
        for cookie in session.configuration.httpCookieStorage?.cookies ?? [] where ZhihuishuClient.isZhihuishuCookie(cookie) {
            try Task.checkCancellation()
            await store.httpCookieStore.setCookie(cookie)
        }
        let directory = makeView(Page.directory)
        defer { directory.stopLoading() }
        var result = ZHSTaskCollection()
        for kind in [ZhihuishuCourse.Kind.shared, .flipped] {
            let key: Page.List = kind == .shared ? .shared : .flipped
            do {
                try await pages(key, in: directory) { row in
                    let entry = try row.directoryEntry(kind)
                    result.courses.append(entry)
                }
            } catch {
                try Task.checkCancellation()
                report(key, error)
                result.missing.append(.directory(kind))
            }
        }
        for course in result.courses {
            try Task.checkCancellation()
            let url: URL
            do {
                if let batch = course.recruitID {
                    pageNumber = 1
                    stage = .sharedMenu
                    sharedURL = nil
                    try await click(Page.openShared, ["batch": batch], in: directory)
                    stage = .sharedDestination
                    url = try await waitFor {
                        if let sharedURL = self.sharedURL { return sharedURL }
                        let value = try await directory.evaluateJavaScript("window.wfSharedListURL || ''")
                        guard let raw = value as? String, raw.hasPrefix(Page.shared + "#/webExamList?recruitId="),
                              let target = URL(string: raw) else { return nil }
                        return target
                    }
                } else {
                    guard let link = URL(string: Page.flipped + "?courseId=" + course.courseID) else {
                        throw ZhihuishuCourseError.invalidList
                    }
                    url = link
                }
            } catch {
                try Task.checkCancellation()
                report(course.kind == .shared ? .shared : .flipped, error)
                result.missing += [.tasks(course, .assignment), .tasks(course, .exam)]
                continue
            }
            var view = makeView(url)
            defer { view.stopLoading() }
            var available = 3
            if course.kind == .shared {
                stage = .pendingTab
                pageNumber = 1
                do {
                    available = try await pendingLists(in: view)
                } catch {
                    try Task.checkCancellation()
                    report(.shared, error)
                    result.missing += [.tasks(course, .assignment), .tasks(course, .exam)]
                    continue
                }
            }
            for kind in [ZhihuishuCourseTask.Kind.assignment, .exam] {
                pageNumber = 1
                let key: Page.List = course.kind == .shared
                    ? (kind == .exam ? .sharedExam : .sharedWork)
                    : (kind == .exam ? .exam : .work)
                do {
                    if course.kind == .shared {
                        stage = .response
                        guard (available & (kind == .exam ? 2 : 1)) != 0 else { throw ListFailure.noListResponse }
                    } else if kind == .exam {
                        stage = .examTab
                        // The flip page shares its currentPage between the two tabs.
                        if try await view.evaluateJavaScript("!!document.querySelector('.ant-pagination')") as? Bool == true {
                            view.stopLoading()
                            view = makeView(url)
                        }
                        try await click(Page.advance, ["action":"examTab"], in: view)
                    }
                    try await pages(key, in: view) { row in
                        if let task = try row.task(in: course, kind: kind) { result.tasks.append(task) }
                    }
                } catch {
                    try Task.checkCancellation()
                    report(key, error)
                    result.missing.append(.tasks(course, kind))
                }
            }
        }
        return try result.result()
    }

    // A fresh official list opens on 未提交. Both requests are started by
    // the same page. Wait once, without consuming either queue or requiring
    // the tab to be visible before the application's initial render.
    private func pendingLists(in view: WKWebView) async throws -> Int {
        var mask = 0
        var reachedList = false
        for _ in 0..<80 {
            try Task.checkCancellation()
            if let blocked { throw blocked }
            if view.url?.host == "onlineexamh5new.zhihuishu.com" {
                let value = try await view.evaluateJavaScript("window.wfPendingLists?.() ?? -2")
                if let flags = value as? Int {
                    if flags == -1 { throw ListFailure.unexpectedTab }
                    if flags >= 0 {
                        reachedList = true
                        mask = flags
                        if flags == 3 { return flags }
                    }
                }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if mask != 0 { return mask }
        throw reachedList ? ListFailure.noListResponse : ListFailure.noListPage
    }

    private func pages(_ key: Page.List, in view: WKWebView, consume: (ZHSListPage.Row) throws -> Void) async throws {
        var seen = Set<String>()
        var expected: Int?
        var cursors = Set<Int>()
        var malformed = false
        pageNumber = 0
        while true {
            pageNumber += 1
            stage = .response
            let data: Data = try await waitFor {
                guard view.url != nil else { return nil }
                let script = "window.wfTakeList?.('\(key.rawValue)') || ''"
                guard let text = try await view.evaluateJavaScript(script) as? String, !text.isEmpty else { return nil }
                if let failure = ListFailure(rawValue: text) { throw failure }
                return Data(text.utf8)
            }
            stage = .decode
            let page = try JSONDecoder().decode(ZHSListPage.self, from: data)
            let previous = seen.count
            for row in page.rows {
                do {
                    let id: String?
                    switch key {
                    case .shared: id = row.recruit
                    case .flipped: id = row.course
                    default: id = row.id
                    }
                    guard let id, !id.isEmpty else { throw ZhihuishuCourseError.invalidList }
                    if seen.insert(id).inserted { try consume(row) }
                } catch {
                    if !malformed {
                        stage = .row
                        report(key, error)
                    }
                    malformed = true
                }
            }
            stage = .pagination
            switch key {
            case .sharedExam: break
            case .sharedWork:
                guard let next = page.next else { throw ZhihuishuCourseError.invalidList }
                if next != -1 {
                    guard seen.count > previous, cursors.insert(next).inserted else { throw ZhihuishuCourseError.invalidList }
                    try await click(Page.advance, ["action": key.rawValue], in: view)
                    continue
                }
            default:
                guard let total = page.total, total >= seen.count, expected == nil || total == expected else {
                    throw ZhihuishuCourseError.invalidList
                }
                expected = total
                if seen.count < total {
                    guard seen.count > previous else { throw ZhihuishuCourseError.invalidList }
                    try await click(Page.advance, ["action": key.rawValue], in: view)
                    continue
                }
            }
            if malformed { stage = .row; throw ZhihuishuCourseError.invalidList }
            return
        }
    }

    private func waitFor<T>(_ check: () async throws -> T?) async throws -> T {
        for _ in 0..<80 {
            try Task.checkCancellation()
            if let value = try await check() { return value }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw ZhihuishuCourseError.timedOut
    }

    private func click(_ script: String, _ arguments: [String: String], in view: WKWebView) async throws {
        try await waitFor {
            let done = try await view.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
            return done as? Bool == true ? () : nil
        }
    }

    private func makeView(_ url: URL) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.preferences.javaScriptCanOpenWindowsAutomatically = url == Page.directory
        config.userContentController.addUserScript(WKUserScript(source: Page.lists,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        view.customUserAgent = ZhihuishuClient.userAgent
        view.uiDelegate = self
        view.navigationDelegate = self
        if url.absoluteString.hasPrefix(Page.shared + "#/webExamList?recruitId=") {
            sharedView = view
            sharedDestination = url
            blocked = nil
            loginHops = 0
        }
        view.load(URLRequest(url: url))
        return view
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, webView.url?.host == Page.directory.host,
           url.absoluteString.hasPrefix(Page.shared + "#/webExamList?recruitId=") {
            sharedURL = url
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        guard let url = action.request.url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return .cancel }
        if webView === sharedView, let list = sharedDestination {
            if url == list { return .allow }
            if loginHops < 12, Page.permitsSharedLogin(url, returningTo: list) {
                loginHops += 1
                return .allow
            }
            switch url.host {
            case "passport.zhihuishu.com": blocked = .blockedPassport
            case "studentexam-api.zhihuishu.com", "taurusexam-api.zhihuishu.com": blocked = .blockedService
            case "onlineexamh5new.zhihuishu.com": blocked = .blockedReturn
            default: blocked = .blockedNavigation
            }
            return .cancel
        }
        let path = "https://" + (url.host ?? "") + url.path
        guard path == Page.directory.absoluteString || path == Page.shared ||
              path == Page.flipped || path + "/" == Page.flipped else { return .cancel }
        return .allow
    }
}
#endif
