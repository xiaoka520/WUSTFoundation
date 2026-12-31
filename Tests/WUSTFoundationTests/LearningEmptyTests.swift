import Foundation
import SwiftSoup
import Testing
@testable import WUSTFoundation

/// Exercise service parsers without live accounts or network access.
struct LearningEmptyTests {
    @Test func weLearnEmptyDirectoryRequiresAnArray() async throws {
        func fetch(_ sample: String) async throws -> [WeLearnPendingTask] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [EmptyLearningProtocol.self]
            config.httpAdditionalHeaders = ["X-Fixture": sample]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            return try await WeLearnPendingTask.fetch(using: session)
        }
        #expect(try await fetch("empty").isEmpty)
        do {
            _ = try await fetch("null")
            Issue.record("Null course list was accepted")
        } catch let failure as WUSTFailure {
            #expect(failure.reason == .null)
            #expect(failure.fieldPath == ["clist"])
        }
    }

    @Test func chaoxingRequiresAnExplicitEmptyDirectory() throws {
        #expect(try ChaoxingCourse.parse("<p>暂无课程</p>").isEmpty)
        #expect(throws: ChaoxingCourseError.missingDirectory) {
            try ChaoxingCourse.parse("<p>系统维护</p>")
        }
    }

    @Test func educgBrokenCardCannotBecomeAnEmptyTaskList() throws {
        let empty = try SwiftSoup.parse("<nav>切换课程</nav><p>暂无作业</p>")
        #expect(try EducgHome.parse(empty, now: .now).isEmpty)
        let damaged = try SwiftSoup.parse("<div>作业时间：无效<a href='?assignID=1'>进入作业</a></div>")
        #expect(throws: EducgError.self) { try EducgHome.parse(damaged, now: .now) }
    }

    @Test func ptaEmptySetAndMissingCollectionDiffer() throws {
        func tasks(_ response: String) throws -> [PTATask] {
            try WUSTOperation.ptaTasks.decode(PTAPage.self, from: Data(response.utf8)).tasks()
        }
        #expect(try tasks(#"{"total":0,"problemSets":[]}"#).isEmpty)
        do {
            _ = try tasks(#"{"total":0}"#)
            Issue.record("Missing problemSets was accepted")
        } catch let failure as WUSTFailure {
            #expect(failure.reason == .missing)
            #expect(failure.fieldPath.last == "problemSets")
        }
    }

    @Test func zhihuishuEmptyDirectoryMustAgreeWithTotal() async throws {
        let api = ZHSNativeLists { endpoint, _ in
            if endpoint == .shared {
                return Data(#"{"code":200,"result":{"totalCount":0,"courseOpenDtos":[]}}"#.utf8)
            }
            return Data(#"{"status":"200","rt":{"totalCount":1,"pageList":[]}}"#.utf8)
        }
        #expect(try await api.directory(.shared).isEmpty)
        await #expect(throws: ZhihuishuListFailure.noProgress) {
            try await api.directory(.flipped)
        }
    }

    @Test func yuketangBlankProfileDoesNotConfirmLogout() throws {
        let expired = Data(#"{"success":false,"login_status":false,"data":null}"#.utf8)
        #expect(try !YuketangSession.verify(expired, studentID: "fixture"))
        do {
            _ = try YuketangSession.verify(Data(), studentID: "fixture")
            Issue.record("Empty profile was accepted")
        } catch let failure as WUSTFailure {
            #expect(failure.reason == .empty)
        }
    }
}

private final class EmptyLearningProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.path == "/ajax/authCourse.aspx",
              let sample = request.value(forHTTPHeaderField: "X-Fixture"),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let text = sample == "empty" ? #"{"ret":0,"clist":[]}"# : #"{"ret":0,"clist":null}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
