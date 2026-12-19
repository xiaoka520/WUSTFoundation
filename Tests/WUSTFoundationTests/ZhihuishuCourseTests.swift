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

extension ZhihuishuCourseTests {
    private static let shared = Data(#"{"code":200,"result":{"totalCount":1,"courseOpenDtos":[{"courseId":1,"recruitId":2,"courseName":"Shared"}]}}"#.utf8)
    private static let flipped = Data(#"{"status":200,"rt":{"totalCount":1,"pageList":[{"courseId":3,"courseName":"Flipped"}]}}"#.utf8)

    @Test func nativeFailuresKeepOtherLists() async throws {
        let reader = ZHSCourseReader(native: ZHSNativeLists { endpoint, _ in
            switch endpoint {
            case .shared: return Self.shared
            case .flipped: return Self.flipped
            case .homework: throw URLError(.timedOut)
            case .exam: return Data(#"{"status":200,"rt":[{"id":7,"courseId":1,"examName":"Exam"}]}"#.utf8)
            }
        }, flipped: { _, kind in
            if kind == .exam { throw ZhihuishuListFailure.structure }
            return []
        })
        let result = try await reader.read()
        #expect(result.exams.map(\.title) == ["Exam"])
        #expect(result.issues.map(\.reason) == [.timedOut, .structure])
        #expect(result.courses.count == 2)
        #expect(result.missingLists == [.tasks(result.courses[0], .assignment), .tasks(result.courses[1], .exam)])
    }

    @Test func unavailableDirectoriesExposeBothFailures() async throws {
        let reader = ZHSCourseReader(native: ZHSNativeLists { endpoint, _ in
            if endpoint == .shared { throw ZhihuishuListFailure.rejected }
            throw ZhihuishuListFailure.http
        }, flipped: { _, _ in Issue.record("No courses available"); return [] })
        await #expect(throws: ZhihuishuCourseError.directoriesFailed(shared: .rejected, flipped: .http)) {
            try await reader.read()
        }
    }

    @Test func missingDirectoryStillReadsOtherCourses() async throws {
        let reader = ZHSCourseReader(native: ZHSNativeLists { endpoint, _ in
            if endpoint == .flipped { return Self.flipped }
            throw ZhihuishuListFailure.http
        }, flipped: { _, _ in [] })
        let result = try await reader.read()
        #expect(result.courses.map(\.kind) == [.flipped])
        #expect(result.missingLists == [.directory(.shared)])
    }

    @Test func identityAndCancellationAbortTheRead() async throws {
        let native = ZHSNativeLists { endpoint, _ in
            if endpoint == .flipped { return Self.flipped }
            throw ZhihuishuListFailure.structure
        }
        await #expect(throws: ZhihuishuLoginError.additionalVerificationRequired) {
            try await ZHSCourseReader(native: native, flipped: { _, _ in
                throw ZhihuishuLoginError.additionalVerificationRequired
            }).read()
        }
        await #expect(throws: CancellationError.self) {
            try await ZHSCourseReader(native: native, flipped: { _, _ in throw CancellationError() }).read()
        }
    }
}
