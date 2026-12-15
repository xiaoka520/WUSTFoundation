import Foundation
import Testing
@testable import WUSTFoundation

struct ZhihuishuCourseTests {
    @Test func pendingCourseTasks() throws {
        let shared = ZhihuishuCourse(kind: .shared, name: "近现代史", courseID: "1", recruitID: "2")
        let flipped = ZhihuishuCourse(kind: .flipped, name: "近现代史", courseID: "3", recruitID: nil)
        let data = Data("""
        {"rows":[{"id":"7","name":"练习10","end":"1797782340000","status":1},
                 {"id":"6","name":"练习2","end":"1797782340000","status":2},
                 {"id":"5","name":"已批阅","status":5},{"id":"4","name":"已截止","end":"1000","status":1},
                 {"id":"3","name":"无截止","status":1},
                 {"id":"7","name":"期末考试","start":"2026-12-14 00:00:00","end":"2026-12-18 23:59:59","duration":120}]}
        """.utf8)
        let rows = try JSONDecoder().decode(ZHSListPage.self, from: data).rows
        var collection = ZHSTaskCollection(courses: [shared, flipped])
        collection.tasks = try rows.dropLast().compactMap { try $0.task(in: flipped, kind: .assignment) }
        let exam = try #require(try rows.last?.task(in: shared, kind: .exam))
        collection.tasks += [exam, exam]
        collection.record(.tasks(flipped, .exam), ZhihuishuListFailure.noProgress)
        let result = try collection.result(now: Date(timeIntervalSince1970: 1797090743))
        #expect(!result.isComplete)
        #expect(result.issues.first?.reason == .noProgress)
        #expect(result.missingLists == [.tasks(flipped, .exam)])
        #expect(result.exams == [exam])
        #expect(exam.deadline == ISO8601DateFormatter().date(from: "2026-12-18T15:59:59Z"))
        #expect(result.assignments.map(\.title) == ["练习2", "练习10", "无截止"])
    }
}

#if canImport(WebKit)
extension ZhihuishuCourseTests {
    @Test func sharedServiceReturnsOnlyToCurrentList() throws {
        let list = try #require(URL(string: ZHSCoursePage.shared + "#/webExamList?recruitId=example%3D%3D"))
        let other = try #require(URL(string: ZHSCoursePage.shared + "#/webExamList?recruitId=other"))
        for path in ["studentexam-api.zhihuishu.com/studentExam", "taurusexam-api.zhihuishu.com/taurusExam"] {
            var service = try #require(URLComponents(string: "https://" + path + "/gateway/f/v1/gologin/login"))
            service.queryItems = [.init(name: "fromurl", value: list.absoluteString)]
            let target = try #require(service.url)
            #expect(ZHSCoursePage.permitsSharedLogin(target, returningTo: list))
            var passport = try #require(URLComponents(string: "https://passport.zhihuishu.com/login"))
            passport.queryItems = [.init(name: "service", value: target.absoluteString)]
            let redirect = try #require(passport.url)
            #expect(ZHSCoursePage.permitsSharedLogin(redirect, returningTo: list))
            #expect(!ZHSCoursePage.permitsSharedLogin(redirect, returningTo: other))
            service.host = "example.org"
            let foreign = try #require(service.url)
            #expect(!ZHSCoursePage.permitsSharedLogin(foreign, returningTo: list))
        }
    }
}
#endif
