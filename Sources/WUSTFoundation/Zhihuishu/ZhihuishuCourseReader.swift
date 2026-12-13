#if canImport(WebKit)
import Foundation
import WebKit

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
                result.missing.append(.directory(kind))
            }
        }
        for course in result.courses {
            try Task.checkCancellation()
            let url: URL
            do {
                if let batch = course.recruitID {
                    sharedURL = nil
                    try await click(Page.openShared, ["batch": batch], in: directory)
                    url = try await waitFor { self.sharedURL }
                } else {
                    guard let link = URL(string: Page.flipped + "?courseId=" + course.courseID) else {
                        throw ZhihuishuCourseError.invalidList
                    }
                    url = link
                }
            } catch {
                try Task.checkCancellation()
                result.missing += [.tasks(course, .assignment), .tasks(course, .exam)]
                continue
            }
            var view = makeView(url)
            defer { view.stopLoading() }
            for kind in [ZhihuishuCourseTask.Kind.assignment, .exam] {
                do {
                    let key: Page.List
                    if course.kind == .shared {
                        key = kind == .exam ? .sharedExam : .sharedWork
                        try await waitFor {
                            let selected = try await view.evaluateJavaScript("document.querySelector('#examStateTabWsj')?.classList.contains('cur') === true")
                            return selected as? Bool == true ? () : nil
                        }
                    } else {
                        key = kind == .exam ? .exam : .work
                        if kind == .exam {
                            // The flip page shares its currentPage between the two tabs.
                            // After paging homework, start exams on a fresh first page.
                            if try await view.evaluateJavaScript("!!document.querySelector('.ant-pagination')") as? Bool == true {
                                view.stopLoading()
                                view = makeView(url)
                            }
                            try await click(Page.advance, ["action":"examTab"], in: view)
                        }
                    }
                    try await pages(key, in: view) { row in
                        if let task = try row.task(in: course, kind: kind) { result.tasks.append(task) }
                    }
                } catch {
                    try Task.checkCancellation()
                    result.missing.append(.tasks(course, kind))
                }
            }
        }
        return try result.result()
    }

    private func pages(_ key: Page.List, in view: WKWebView, consume: (ZHSListPage.Row) throws -> Void) async throws {
        var seen = Set<String>()
        var expected: Int?
        var cursors = Set<Int>()
        var malformed = false
        while true {
            let data: Data = try await waitFor {
                guard view.url != nil else { return nil }
                let script = "window.wfTakeList?.('\(key.rawValue)') || ''"
                guard let text = try await view.evaluateJavaScript(script) as? String, !text.isEmpty else { return nil }
                return Data(text.utf8)
            }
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
                } catch { malformed = true }
            }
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
            if malformed { throw ZhihuishuCourseError.invalidList }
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
        let path = "https://" + (url.host ?? "") + url.path
        guard path == Page.directory.absoluteString || path == Page.shared ||
              path == Page.flipped || path + "/" == Page.flipped else { return .cancel }
        return .allow
    }
}
#endif
