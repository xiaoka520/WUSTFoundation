import Foundation
import Testing
@testable import WUSTFoundation

struct ZhihuishuNativeListTests {
    private let course = ZhihuishuCourse(kind: .shared, name: "Course", courseID: "8", recruitID: "42")

    @Test func parameterBootstrapIsIsolatedAndRandomized() throws {
        for service in [ZHSListEncoder.Service.directory, .shared] {
            let first = try ZHSListEncoder.request(service)
            let second = try ZHSListEncoder.request(service)
            let url = try #require(first.url)
            #expect(url.scheme == "https")
            #expect(url.host == "appcomm-user.zhihuishu.com")
            #expect(url.path == "/app-commserv-user/c/has")
            #expect(first.httpMethod == "GET")
            #expect(!first.httpShouldHandleCookies)
            #expect(first.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(first.url != second.url)
            let fields = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(fields.map(\.name) == ["uid"])
            let value = try #require(fields.first?.value)
            #expect(Data(base64Encoded: value)?.count == 128)
        }
    }

    @Test func invalidBootstrapBlocksAreRejected() throws {
        for count in [0, 127, 128, 129] {
            let value = Data(repeating: 0, count: count).base64EncodedString()
            let data = try JSONSerialization.data(withJSONObject: ["rt": ["sl": value]])
            #expect(throws: ZhihuishuListFailure.invalid) {
                try ZHSListEncoder.context(data, service: .directory)
            }
        }
    }

    @Test func nativeEncoderMatchesIndependentAESFixture() throws {
        let parameters = ["status": 0, "pageSize": 5, "pageNo": 1]
        let encoded = try ZHSListEncoder.seal(parameters, key: Data("0123456789abcdef".utf8))
        #expect(encoded == "7F27ljoRtDXdXC4Ur/jFoHHlB5kNJLyB8qU/tUZFluPoiqoxBdRraZHrAZzPxXoV")
        #expect(throws: ZhihuishuLoginError.encryptionFailed) {
            try ZHSListEncoder.seal(parameters, key: Data())
        }
    }

    @Test func requestEnvelopesKeepPlusSignsAndOnlyDirectoriesHaveDates() throws {
        for endpoint in [ZHSNativeLists.Endpoint.shared, .flipped, .homework, .exam] {
            let request = endpoint.request(encoded: "a+b/==")
            let url = try #require(request.url)
            #expect(url.scheme == "https")
            #expect(request.httpMethod == (endpoint == .flipped ? "GET" : "POST"))
            let fields = try #require(url.query ?? request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
            #expect(fields.contains("a%2Bb"))
            #expect(fields.contains("&date=") == endpoint.directory)
            #expect((url.query == nil) == (request.httpBody != nil))
        }
    }

    @Test func nativeDirectoriesPreserveDistinctBatches() async throws {
        let api = ZHSNativeLists { endpoint, params in
            #expect(params["pageSize"] == 5)
            if endpoint == .flipped {
                #expect(params["pageNum"] == 1)
                return Data(#"{"status":"200","rt":{"totalCount":1,"pageList":[{"courseId":"7","courseName":"Flip"}]}}"#.utf8)
            }
            #expect(endpoint == .shared && params["status"] == 0)
            let batch = 41 + (params["pageNo"] ?? 0)
            return Data(#"{"code":200,"result":{"totalCount":2,"courseOpenDtos":[{"courseId":8,"courseName":"Course","recruitId":\#(batch)}]}}"#.utf8)
        }
        let rows = try await api.directory(.shared)
        #expect(rows.map(\.recruitID) == ["42", "43"])
        #expect(try await api.directory(.flipped).first?.courseID == "7")
    }

    @Test func sharedPendingUsesCursorAndPreservesExamDuration() async throws {
        let api = ZHSNativeLists { endpoint, params in
            #expect(params["flag"] == 1 && params["courseId"] == 8 && params["recruitId"] == 42)
            if endpoint == .exam {
                #expect(params["pageNum"] == nil)
                return Data(#"{"status":"200","rt":[{"examId":"5","courseId":8,"examName":"Exam","limitTime":90}]}"#.utf8)
            }
            #expect(endpoint == .homework && params["pageSize"] == 100)
            if params["pageNum"] == 0 {
                return Data(#"{"status":"200","rt":{"next":7,"studentHomeworkList":[{"id":1,"examName":"A","courseId":8}]}}"#.utf8)
            }
            #expect(params["pageNum"] == 7)
            return Data(#"{"status":200,"rt":{"next":-1,"studentHomeworkList":[{"id":2,"examName":"B","courseId":"8"}]}}"#.utf8)
        }
        let assignments = try await api.pending(course, kind: .assignment)
        #expect(assignments.map(\.title) == ["A", "B"])
        #expect(try await api.pending(course, kind: .exam).first?.durationMinutes == 90)
    }

    @Test func emptyShapesAreExplicitAndRejectionsNeverMeanEmpty() async throws {
        let api = ZHSNativeLists { endpoint, _ in
            Data((endpoint == .homework ? #"{"status":"200","rt":{"next":-1}}"# : #"{"status":"200","rt":{}}"#).utf8)
        }
        #expect(try await api.pending(course, kind: .exam).isEmpty)
        #expect(try await api.pending(course, kind: .assignment).isEmpty)
        let denied = ZHSNativeLists { _, _ in Data(#"{"status":"200","code":-3,"rt":{}}"#.utf8) }
        await #expect(throws: ZhihuishuListFailure.rejected) {
            try await denied.pending(course, kind: .exam)
        }
        let broken = ZHSNativeLists { _, _ in Data(#"{"status":"200","rt":{}}"#.utf8) }
        await #expect(throws: ZhihuishuListFailure.missingCursor) {
            try await broken.pending(course, kind: .assignment)
        }
    }

    @Test func repeatedCursorsAndWrongEnrollmentsAreRejected() async throws {
        let repeated = ZHSNativeLists { _, _ in
            Data(#"{"status":200,"rt":{"next":0,"studentHomeworkList":[{"id":1,"examName":"A"}]}}"#.utf8)
        }
        await #expect(throws: ZhihuishuListFailure.repeatedCursor) {
            try await repeated.pending(course, kind: .assignment)
        }
        let other = ZHSNativeLists { _, _ in
            Data(#"{"status":200,"rt":[{"examId":1,"examName":"A","recruitId":43}]}"#.utf8)
        }
        await #expect(throws: ZhihuishuListFailure.courseMismatch) {
            try await other.pending(course, kind: .exam)
        }
    }
}

extension ZhihuishuNativeListTests {
    @Test(arguments: [ZHSNativeLists.Endpoint.homework, .exam])
    func onlyTheOriginalSharedListReceivesTheReplayedForm(_ endpoint: ZHSNativeLists.Endpoint) async throws {
        let service = endpoint.url.absoluteString
        let request = endpoint.request(encoded: "test")
        let destinations = ["https://passport.zhihuishu.com?service=" + service,
                            "https://passport.zhihuishu.com/login?service=" + service,
                            service + "?ticket=example", service]
        var calls = [URLRequest]()
        let data = try await endpoint.fetch(request) { req, _ in
            calls.append(req)
            let next = destinations.dropFirst(calls.count - 1).first
            return (Data("OK".utf8), HTTPURLResponse(url: req.url!, statusCode: next == nil ? 200 : 302,
                    httpVersion: nil, headerFields: next.map { ["Location": $0] })!)
        }
        #expect(data == Data("OK".utf8))
        #expect(calls[1].url?.path == "/")
        #expect(calls.map(\.httpMethod) == ["POST", "GET", "GET", "GET", "POST"])
        #expect(calls.dropFirst().dropLast().allSatisfy { $0.httpBody == nil })
        #expect(calls.last == request)
    }

    @Test func untrustedSharedServiceNeverReceivesRequests() async throws {
        let endpoint = ZHSNativeLists.Endpoint.homework
        let request = endpoint.request(encoded: "test")
        for target in ["https://passport.zhihuishu.com/login?service=" + ZHSNativeLists.Endpoint.exam.url.absoluteString,
                       "https://example.invalid/login?service=" + endpoint.url.absoluteString,
                       "https://passport.zhihuishu.com/login?service=" + endpoint.url.absoluteString + "&other=1"] {
            var calls = 0
            await #expect(throws: ZhihuishuListFailure.blockedPassport) {
                try await endpoint.fetch(request) { req, _ in
                    calls += 1
                    return (Data(), HTTPURLResponse(url: req.url!, statusCode: 302, httpVersion: nil,
                                                     headerFields: ["Location": target])!)
                }
            }
            #expect(calls == 1)
        }
    }

    @Test func callbackMustMatchAndTheSecondRedirectStops() async throws {
        let endpoint = ZHSNativeLists.Endpoint.exam
        let request = endpoint.request(encoded: "test")
        let service = endpoint.url.absoluteString
        let login = "https://passport.zhihuishu.com/login?service=" + service
        for valid in [false, true] {
            let callback = (valid ? service : ZHSNativeLists.Endpoint.homework.url.absoluteString) + "?ticket=example"
            var redirects = [login, callback, service, login]
            let expected: ZhihuishuListFailure = valid ? .http : .blockedReturn
            await #expect(throws: expected) {
                try await endpoint.fetch(request) { req, _ in
                    let next = try #require(redirects.first)
                    redirects.removeFirst()
                    return (Data(), HTTPURLResponse(url: req.url!, statusCode: 302, httpVersion: nil,
                                                     headerFields: ["Location": next])!)
                }
            }
            #expect(redirects.count == (valid ? 0 : 2))
        }
    }
}
