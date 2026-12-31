import Foundation
import Testing
@testable import WUSTFoundation
struct ChaoxingRecoveryTests {
    private actor Requests {
        var calls: [String: Int] = [:]
        func record(_ key: String) -> Int {
            calls[key, default: 0] += 1
            return calls[key]!
        }
    }
    @Test func boundsConcurrentListsAndPreservesTieOrder() async throws {
        actor Probe {
            var active = 0
            var peak = 0
            func read() async throws {
                active += 1
                peak = max(peak, active)
                defer { active -= 1 }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let probe = Probe()
        let url = URL(string: ChaoxingCourses.middle)!
        let courses = (1...7).map { ChaoxingCourse(name: String($0), course: "1", clazz: String($0), cpi: "3", entry: url) }
        let result = try await ChaoxingCourses.collect(courses) { course, icon in
            try await probe.read()
            return ([ChaoxingCourseTask(courseName: course.name, title: "任务", icon: icon,
                                        deadline: nil, remainingText: nil)], nil)
        }
        #expect(await probe.peak == 3)
        #expect(result.exams.map(\.courseName) == courses.map(\.name))
        #expect(result.assignments.map(\.courseName) == courses.flatMap { [$0.name, $0.name] })
    }
    @Test func recoversElevenMissingListsWithoutReloadingAI() async throws {
        let url = URL(string: ChaoxingCourses.middle)!
        let courses = (0..<7).map { ChaoxingCourse(name: "课", course: "1", clazz: String($0), cpi: "3", entry: url) }
        let requests = Requests()
        let result = try await ChaoxingCourses.collect(courses) { course, icon in
            let index = Int(course.clazz)!
            let first = await requests.record(course.clazz + icon.rawValue) == 1
            if first && ((index == 1 && icon == .homework) || (index >= 2 && icon != .aiPractice)) {
                throw URLError(.networkConnectionLost)
            }
            let count = index == 1 ? (icon == .aiPractice ? 10 : icon == .homework ? 9 : 0) : 0
            return ((0..<count).map { ChaoxingCourseTask(courseName: course.name, title: String($0),
                icon: icon, deadline: nil, remainingText: nil) }, nil)
        }
        let calls = await requests.calls
        #expect(calls.values.filter { $0 == 2 }.count == 11)
        #expect(result.missingLists.isEmpty)
        #expect(result.assignments.count == 19)
    }
    @Test func retriesOnlyFailedListsAndKeepsPartialRows() async throws {
        let url = URL(string: ChaoxingCourses.middle)!
        let courses = (1...2).map { ChaoxingCourse(name: "英语", course: "1", clazz: String($0), cpi: "3", entry: url) }
        let requests = Requests()
        let result = try await ChaoxingCourses.collect(courses) { course, icon in
            let key = course.clazz + icon.rawValue
            let attempt = await requests.record(key)
            let task = ChaoxingCourseTask(courseName: course.name, title: key, icon: icon, deadline: nil, remainingText: nil)
            if key == "1exam", attempt == 1 { throw URLError(.timedOut) }
            if key == "2exam" { throw ChaoxingInboxError.unexpectedStatusCode(403) }
            if key == "2homework", attempt == 2 { throw URLError(.networkConnectionLost) }
            return ([task], icon == .homework && attempt == 1 ? .invalidPagination : nil)
        }
        let calls = await requests.calls
        #expect(calls == ["1exam": 2, "1homework": 2, "1aiPractice": 1, "2exam": 1, "2homework": 2, "2aiPractice": 1])
        #expect(result.exams.map(\.title) == ["1exam"])
        #expect(result.assignments.count == 4)
        #expect(Set(result.assignments.map(\.title)).count == 4)
        #expect(result.missingLists.map(\.icon) == [.exam, .homework])
        #expect(result.missingLists.map(\.failureReason) == [.http(403), .network(.networkConnectionLost)])
    }
}
