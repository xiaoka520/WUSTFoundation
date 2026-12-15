import Foundation
import Testing
@testable import WUSTFoundation

struct ChaoxingRecoveryTests {
    @Test func recoversElevenMissingListsWithoutReloadingAI() async throws {
        let url = URL(string: ChaoxingCourses.middle)!
        let courses = (0..<7).map { ChaoxingCourse(name: "课", course: "1", clazz: String($0), cpi: "3", entry: url) }
        var seen = Set<String>()
        var retries = 0
        let result = try await ChaoxingCourses.collect(courses) { course, icon in
            let index = Int(course.clazz)!
            let first = seen.insert(course.clazz + icon.rawValue).inserted
            if first && ((index == 1 && icon == .homework) || (index >= 2 && icon != .aiPractice)) {
                throw URLError(.networkConnectionLost)
            }
            if !first { retries += 1 }
            let count = index == 1 ? (icon == .aiPractice ? 10 : icon == .homework ? 9 : 0) : 0
            return ((0..<count).map { ChaoxingCourseTask(courseName: course.name, title: String($0),
                icon: icon, deadline: nil, remainingText: nil) }, nil)
        }
        #expect(retries == 11)
        #expect(result.missingLists.isEmpty)
        #expect(result.assignments.count == 19)
    }

    @Test func retriesOnlyFailedListsAndKeepsPartialRows() async throws {
        let url = URL(string: ChaoxingCourses.middle)!
        let courses = (1...2).map { ChaoxingCourse(name: "英语", course: "1", clazz: String($0), cpi: "3", entry: url) }
        var calls: [String: Int] = [:]
        let result = try await ChaoxingCourses.collect(courses) { course, icon in
            let key = course.clazz + icon.rawValue
            calls[key, default: 0] += 1
            let task = ChaoxingCourseTask(courseName: course.name, title: key, icon: icon, deadline: nil, remainingText: nil)
            if key == "1exam", calls[key] == 1 { throw URLError(.timedOut) }
            if key == "2exam" { throw ChaoxingInboxError.unexpectedStatusCode(403) }
            if key == "2homework", calls[key] == 2 { throw URLError(.networkConnectionLost) }
            return ([task], icon == .homework && calls[key] == 1 ? .invalidPagination : nil)
        }
        #expect(calls == ["1exam": 2, "1homework": 2, "1aiPractice": 1, "2exam": 1, "2homework": 2, "2aiPractice": 1])
        #expect(result.exams.map(\.title) == ["1exam"])
        #expect(result.assignments.count == 4)
        #expect(Set(result.assignments.map(\.title)).count == 4)
        #expect(result.missingLists.map(\.icon) == [.exam, .homework])
    }
}
