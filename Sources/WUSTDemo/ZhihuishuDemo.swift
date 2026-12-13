#if os(macOS)
import AppKit
import SwiftUI
import WUSTFoundation

@MainActor
final class ZhihuishuDemo: NSObject, NSWindowDelegate {
    private let studentID: String
    private var password: String
    private var signedInClient: ZhihuishuClient?
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 540),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private var completion: CheckedContinuation<Void, Error>?

    init(studentID: String, password: String) {
        self.studentID = studentID
        self.password = password
    }

    static func preview() async throws {
        try await ZhihuishuDemo(studentID: "", password: "").run()
    }

    func run(readTasks: Bool = false) async throws {
        NSApplication.shared.setActivationPolicy(.regular)
        window.title = "智慧树 · 原生学号登录"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: ZhihuishuLoginView(studentID: studentID, password: password,
            onSignedIn: { [weak self] value in
                self?.signedInClient = value
                self?.finish(.success(()))
            }, onCancel: { [weak self] in self?.finish(.failure(CancellationError())) }))
        password = ""
        defer {
            window.contentView = nil
            if let signedInClient { Task { await signedInClient.logout() } }
        }
        try await withCheckedThrowingContinuation { pending in
            completion = pending
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
        }
        print("智慧树已确认登录。")
        guard readTasks, let signedInClient else { return }
        let result = try await signedInClient.fetchCourseTasks()
        for kind in [ZhihuishuCourse.Kind.shared, .flipped] {
            let name = kind == .shared ? "共享课" : "翻转课"
            let courses = result.courses.filter { $0.kind == kind }.count
            let assignments = result.assignments.filter { $0.course.kind == kind }.count
            let exams = result.exams.filter { $0.course.kind == kind }.count
            print("\(name)共 \(courses) 门，待完成作业 \(assignments) 项，考试 \(exams) 场。")
        }
        for issue in result.missingLists {
            switch issue {
            case .directory(let kind): print("课程目录未读全（\(kind.rawValue)）。")
            case .tasks(let course, let kind): print("任务列表未读全（\(course.kind.rawValue) / \(kind.rawValue)）。")
            }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let pending = completion
        completion = nil
        window.close()
        pending?.resume(with: result)
    }

    func windowWillClose(_ notification: Notification) {
        completion?.resume(throwing: CancellationError())
        completion = nil
    }
}
#endif
