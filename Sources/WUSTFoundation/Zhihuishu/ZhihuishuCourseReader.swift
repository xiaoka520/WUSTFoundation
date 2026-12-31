import Foundation
extension ZhihuishuSchoolSession {
    /// 读取共享课和翻转课任务，调用方应检查结果中缺失的列表。
    public func fetchCourseTasks() async throws -> ZhihuishuCourseTasks {
        do { return try await fetchCourseTasksCore() }
        catch { throw WUSTOperation.zhihuishuCourses.outward(error) }
    }

    func fetchCourseTasksCore() async throws -> ZhihuishuCourseTasks {
        try await withCourseSession { session in
            let reader = ZHSCourseReader(
                native: .client(session: session, encoder: ZHSListEncoder()),
                flipped: ZHSFlippedLists(session: session).read
            )
            return try await reader.read()
        }
    }
}
struct ZHSCourseReader: Sendable {
    let native: ZHSNativeLists
    let flipped: @Sendable (ZhihuishuCourse, ZhihuishuCourseTask.Kind) async throws -> [ZhihuishuCourseTask]
    func read() async throws -> ZhihuishuCourseTasks {
        var result = ZHSTaskCollection()
        for kind in [ZhihuishuCourse.Kind.shared, .flipped] {
            do {
                result.courses += try await native.directory(kind)
            } catch {
                try Self.checkFailure(error)
                result.record(.directory(kind), error)
            }
        }
        let courses = result.courses
        var sections = Array(repeating: ZHSTaskCollection(), count: courses.count)
        try await withThrowingTaskGroup(of: (Int, ZHSTaskCollection).self) { group in
            for (index, course) in courses.enumerated() {
                if index >= 2, let (slot, section) = try await group.next() {
                    sections[slot] = section
                }
                try Task.checkCancellation()
                group.addTask { (index, try await read(course)) }
            }
            for try await (slot, section) in group { sections[slot] = section }
        }
        try Task.checkCancellation()
        for section in sections {
            result.tasks += section.tasks
            result.issues += section.issues
        }
        return try result.result()
    }
    private func read(_ course: ZhihuishuCourse) async throws -> ZHSTaskCollection {
        var section = ZHSTaskCollection()
        for kind in [ZhihuishuCourseTask.Kind.assignment, .exam] {
            try Task.checkCancellation()
            do {
                switch course.kind {
                case .shared: section.tasks += try await native.pending(course, kind: kind)
                case .flipped: section.tasks += try await flipped(course, kind)
                }
            } catch {
                try Self.checkFailure(error)
                section.record(.tasks(course, kind), error)
            }
        }
        return section
    }
    private static func checkFailure(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || error as? ZhihuishuLoginError == .additionalVerificationRequired {
            throw error
        }
    }
}
