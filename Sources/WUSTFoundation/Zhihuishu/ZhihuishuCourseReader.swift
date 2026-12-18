#if canImport(WebKit)
import Foundation
import WebKit
import OSLog

extension ZhihuishuClient {
    /// Reads the two enrolled course directories and their pending work and exams.
    public func fetchCourseTasks() async throws -> ZhihuishuCourseTasks {
        try await withCourseSession { session in
            try await ZHSCourseReader().read(using: session)
        }
    }
}

@MainActor
enum ZHSCourseResources {
    // These invisible pages need scripts, CSS layout and XHR for tab and pagination state.
    // Login and verification views have separate configurations.
    static let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image","font","media"]},"action":{"type":"block"}}]"#
    private static var compiled: WKContentRuleList?
    static func contentRules() async -> WKContentRuleList? {
        if let compiled { return compiled }
        compiled = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "WF.Zhihuishu.CourseResources.v1", encodedContentRuleList: rules)
        return compiled
    }
}

@MainActor
private final class ZHSCourseReader: NSObject, WKUIDelegate, WKNavigationDelegate {
    typealias Page = ZHSCoursePage
    // Keep WebKit uninitialized until a list actually needs the page fallback.
    private var browserStore: WKWebsiteDataStore?
    private var store: WKWebsiteDataStore {
        if let browserStore { return browserStore }
        let created = WKWebsiteDataStore.nonPersistent()
        browserStore = created
        return created
    }
    private var resourceRules: WKContentRuleList?

    init(store: WKWebsiteDataStore? = nil) {
        self.browserStore = store
        super.init()
    }

    private var sharedURL: URL?
    private weak var sharedView: WKWebView?
    private var sharedDestination: URL?
    private var loginHops = 0
    private var blocked: ListFailure?
    private let logger = Logger(subsystem: "WUSTFoundation", category: "ZhihuishuCourses")
    private enum Stage: String {
        case directory, sharedMenu, sharedDestination, pendingTab, examTab, response, decode, row, pagination
    }
    private typealias ListFailure = ZhihuishuListFailure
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
        let encoder = ZHSListEncoder()
        let native = ZHSNativeLists.client(session: session, encoder: encoder)
        var result = ZHSTaskCollection()
        var menu: WKWebView?
        defer { menu?.stopLoading() }
        var unresolved = Set<ZhihuishuCourse.Kind>()
        for kind in [ZhihuishuCourse.Kind.shared, .flipped] {
            do {
                result.courses += try await native.directory(kind)
            } catch {
                try Task.checkCancellation()
                report(kind == .shared ? .shared : .flipped, error)
                unresolved.insert(kind)
            }
        }
        if !unresolved.isEmpty {
            menu = try await readWebDirectory(using: session, unresolved: unresolved, into: &result)
        }

        var missing: [ZhihuishuCourse: [ZhihuishuCourseTask.Kind]] = [:]
        for course in result.courses where course.kind == .shared {
            for kind in [ZhihuishuCourseTask.Kind.assignment, .exam] {
                do {
                    result.tasks += try await native.pending(course, kind: kind)
                } catch {
                    try Task.checkCancellation()
                    report(kind == .exam ? .sharedExam : .sharedWork, error)
                    missing[course, default: []].append(kind)
                }
            }
        }
        // Open the official directory only when its shared-course navigation is needed.
        if !missing.isEmpty, menu == nil {
            try await prepareBrowser(session)
            let directory = makeView(Page.directory)
            menu = directory
            _ = try await readDirectory(.shared, in: directory)
        }
        try await readCourses(in: menu, session: session, into: &result, missing: missing)
        return try result.result()
    }

    private func prepareBrowser(_ session: URLSession) async throws {
        for cookie in session.configuration.httpCookieStorage?.cookies ?? [] where ZhihuishuClient.isZhihuishuCookie(cookie) {
            try Task.checkCancellation()
            await store.httpCookieStore.setCookie(cookie)
        }
        resourceRules = await ZHSCourseResources.contentRules()
        try Task.checkCancellation()
    }

    private func readWebDirectory(using session: URLSession, unresolved: Set<ZhihuishuCourse.Kind>,
                                  into result: inout ZHSTaskCollection) async throws -> WKWebView {
        try await prepareBrowser(session)
        let directory = makeView(Page.directory)
        var menu = directory
        var retry: WKWebView?
        defer {
            if menu !== directory { directory.stopLoading() }
            if menu !== retry { retry?.stopLoading() }
        }
        for kind in [ZhihuishuCourse.Kind.shared, .flipped] where unresolved.contains(kind) {
            var section = try await readDirectory(kind, in: directory)
            if !section.issues.isEmpty {
                let fresh = retry ?? makeView(Page.directory)
                retry = fresh
                let second = try await readDirectory(kind, in: fresh)
                if second.issues.isEmpty || second.courses.count > section.courses.count {
                    section = second
                    if kind == .shared { menu = fresh }
                }
            }
            result.courses += section.courses
            result.issues += section.issues
        }
        return menu
    }

    private func readDirectory(_ kind: ZhihuishuCourse.Kind, in view: WKWebView) async throws -> ZHSTaskCollection {
        let key: Page.List = kind == .shared ? .shared : .flipped
        var section = ZHSTaskCollection()
        do {
            try await pages(key, in: view) { row in
                section.courses.append(try row.directoryEntry(kind))
            }
        } catch {
            try Task.checkCancellation()
            report(key, error)
            section.record(.directory(kind), error)
        }
        return section
    }

    private func readCourses(in directory: WKWebView?, session: URLSession, into result: inout ZHSTaskCollection,
                             missing: [ZhihuishuCourse: [ZhihuishuCourseTask.Kind]]) async throws {
        let courses = result.courses
        var sections = Array(repeating: ZHSTaskCollection(), count: courses.count)
        try await withThrowingTaskGroup(of: (Int, ZHSTaskCollection).self) { group in
            var inFlight = 0
            for (index, course) in courses.enumerated() {
                if inFlight == 2, let (slot, section) = try await group.next() {
                    sections[slot] = section
                    inFlight -= 1
                }
                try Task.checkCancellation()
                let kinds = course.kind == .shared ? missing[course] ?? [] : [.assignment, .exam]
                if kinds.isEmpty { continue }
                let url: URL
                do {
                    if let batch = course.recruitID {
                        guard let directory else { throw ListFailure.noListPage }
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
                            throw ListFailure.invalidCourse
                        }
                        url = link
                    }
                } catch {
                    try Task.checkCancellation()
                    report(course.kind == .shared ? .shared : .flipped, error)
                    for kind in kinds { sections[index].record(.tasks(course, kind), error) }
                    continue
                }
                // Only the directory owns the popup destination. Each list page
                // has its own navigation delegate, login state and pagination.
                let reader = ZHSCourseReader(store: browserStore)
                reader.resourceRules = resourceRules
                group.addTask {
                    (index, try await reader.readCourse(course, at: url, session: session, kinds: kinds))
                }
                inFlight += 1
            }
            for try await (index, section) in group { sections[index] = section }
        }
        try Task.checkCancellation()
        for section in sections {
            result.tasks += section.tasks
            result.issues += section.issues
        }
    }

    private func readCourse(_ course: ZhihuishuCourse, at url: URL, session: URLSession,
                            kinds: [ZhihuishuCourseTask.Kind]) async throws -> ZHSTaskCollection {
        try Task.checkCancellation()
        var result = ZHSTaskCollection()
        var remaining = kinds
        if course.kind == .flipped {
            let client = ZHSFlippedLists(session: session)
            for kind in remaining {
                do {
                    result.tasks += try await client.read(course, kind: kind)
                    remaining.removeAll { $0 == kind }
                } catch ZhihuishuLoginError.additionalVerificationRequired {
                    throw ZhihuishuLoginError.additionalVerificationRequired
                } catch {
                    try Task.checkCancellation()
                    if error is URLError {
                        // A transport failure should not start a second, heavier browser request.
                        result.record(.tasks(course, kind), error)
                        remaining.removeAll { $0 == kind }
                    }
                    // Other failures retain the original page reader only for the affected list.
                }
            }
            if remaining.isEmpty { return result }
        }
        try Task.checkCancellation()
        if resourceRules == nil { try await prepareBrowser(session) }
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
                for kind in remaining { result.record(.tasks(course, kind), error) }
                return result
            }
        }
        for kind in remaining {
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
                result.record(.tasks(course, kind), error)
            }
        }
        return result
    }

    // Poll quickly during the first 200 ms, then back off. Keep the 16 s budget.
    private func waitForNextPoll(_ attempt: Int) async throws {
        try await Task.sleep(nanoseconds: attempt < 4 ? 50_000_000 : 200_000_000)
    }

    // A fresh official list opens on 未提交. Both requests are started by
    // the same page. Wait once, without consuming either queue or requiring
    // the tab to be visible before the application's initial render.
    private func pendingLists(in view: WKWebView) async throws -> Int {
        var mask = 0
        var reachedList = false
        for attempt in 0..<83 {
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
            try await waitForNextPoll(attempt)
        }
        if mask != 0 { return mask }
        throw reachedList ? ListFailure.noListResponse : ListFailure.noListPage
    }

    private func pages(_ key: Page.List, in view: WKWebView, consume: (ZHSListPage.Row) throws -> Void) async throws {
        var seen = Set<String>()
        var expected: Int?
        var cursors = Set<Int>()
        var firstRowError: Error?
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
                    guard let id, !id.isEmpty else { throw ListFailure.missingID }
                    if seen.insert(id).inserted { try consume(row) }
                } catch {
                    if firstRowError == nil { firstRowError = error }
                }
            }
            stage = .pagination
            switch key {
            case .sharedExam: break
            case .sharedWork:
                guard let next = page.next else { throw ListFailure.missingCursor }
                if next != -1 {
                    guard cursors.insert(next).inserted else { throw ListFailure.repeatedCursor }
                    guard seen.count > previous else { throw ListFailure.noProgress }
                    try await click(Page.advance, ["action": key.rawValue], in: view)
                    continue
                }
            default:
                guard let total = page.total, total >= seen.count, expected == nil || total == expected else {
                    throw ListFailure.invalidTotal
                }
                expected = total
                if seen.count < total {
                    guard seen.count > previous else { throw ListFailure.noProgress }
                    try await click(Page.advance, ["action": key.rawValue], in: view)
                    continue
                }
            }
            if let firstRowError { stage = .row; throw firstRowError }
            return
        }
    }

    private func waitFor<T>(_ check: () async throws -> T?) async throws -> T {
        for attempt in 0..<83 {
            try Task.checkCancellation()
            if let value = try await check() { return value }
            try await waitForNextPoll(attempt)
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
        if let resourceRules { config.userContentController.add(resourceRules) }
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
