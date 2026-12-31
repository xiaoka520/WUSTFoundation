import Foundation
import CommonCrypto
import Testing
@testable import WUSTFoundation

struct AuthServerLoginPreparationTests {
    @Test func portalPreparationTargetsPortalCASInsteadOfTeaching() async throws {
        let fixture = try PreparationFixture()
        defer { fixture.close() }
        let preparation = try await AuthServerLoginService().prepare(
            service: SchoolLoginDestination.campusShuttle.serviceURL, using: fixture.session, diagnostics: nil
        )
        let request = try #require(fixture.requests().first)
        let url = try #require(request.url)
        let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "service" }?.value
        #expect(target == "https://portal.wust.edu.cn/shiro-cas")
        #expect(preparation.service.absoluteString == target)
    }

    @Test func remainingWaitUsesElapsedPreparationTime() throws {
        let challenge = try SliderCaptchaTests.challenge()
        let solution = try SliderCaptchaSolver().solve(challenge)
        let value = PreparedSliderCaptcha(challenge: challenge, solution: solution,
            payload: SliderVerificationPayload(solution: solution), startedAtNanoseconds: 10_000_000_000)
        #expect(value.remainingWaitNanoseconds(now: 10_000_000_000) == 1_400_000_000)
        #expect(value.remainingWaitNanoseconds(now: 10_900_000_000) == 500_000_000)
        #expect(value.remainingWaitNanoseconds(now: 11_400_000_000) == 0)
        #expect(value.remainingWaitNanoseconds(now: 15_000_000_000) == 0)
    }

    @Test func preparationMakesNoPostsAndSubmissionUsesTheExactPreparedPayload() async throws {
        let fixture = try PreparationFixture()
        defer { fixture.close() }
        let service = AuthServerLoginService()
        let preparation = try await service.prepare(using: fixture.session, diagnostics: nil)
        #expect(fixture.requests().map(\.httpMethod) == ["GET", "GET"])
        let warmed = try elapsed(preparation)
        let slider = try #require(warmed.captcha)
        try await service.login(username: "synthetic-account", password: "synthetic-password",
            preparation: warmed, using: fixture.session, maxSliderAttempts: 1, diagnostics: nil)
        let requests = fixture.requests()
        #expect(requests.count == 4)
        #expect(requests[2].url?.path == "/authserver/common/verifySliderCaptcha.htl")
        #expect(requests[3].url?.path == "/authserver/login")
        let actual = try JSONDecoder().decode(SliderCaptchaTrace.self, from: decryptedPayload(requests[2]))
        #expect(actual.tracks.map(\.a) == slider.payload.tracks.map(\.a))
        #expect(actual.tracks.map(\.b) == slider.payload.tracks.map(\.b))
        #expect(actual.tracks.map(\.c) == slider.payload.tracks.map(\.c))
        let body = try #require(requests[3].httpBody)
        #expect(!String(decoding: body, as: UTF8.self).contains("synthetic-password"))
        #expect(String(decoding: body, as: UTF8.self).contains("execution=fixture-execution-1"))
    }

    @Test func oldPreparationRefreshesBothFormAndChallengeBeforeSubmission() async throws {
        let fixture = try PreparationFixture()
        defer { fixture.close() }
        let service = AuthServerLoginService()
        let first = try await service.prepare(using: fixture.session, diagnostics: nil)
        let old = AuthServerLoginPreparation(loginURL: first.loginURL, service: first.service,
            html: first.html, captcha: first.captcha, createdAt: Date().addingTimeInterval(-31))
        #expect(!old.isFresh())
        #expect(!first.isFresh(now: first.createdAt.addingTimeInterval(-1)))
        try await service.login(username: "synthetic-account", password: "synthetic-password",
            preparation: old, using: fixture.session, maxSliderAttempts: 1, diagnostics: nil)
        let requests = fixture.requests()
        #expect(requests.count == 6)
        let body = try #require(requests.last?.httpBody)
        #expect(String(decoding: body, as: UTF8.self).contains("execution=fixture-execution-2"))
    }

    @Test func rejectedPreparationUsesANewChallengeAndKeepsPasswordLast() async throws {
        let fixture = try PreparationFixture(codes: [0, 1])
        defer { fixture.close() }
        let service = AuthServerLoginService()
        let first = try await service.prepare(using: fixture.session, diagnostics: nil)
        try await service.login(username: "synthetic-account", password: "synthetic-password",
            preparation: elapsed(first), using: fixture.session, maxSliderAttempts: 2, diagnostics: nil)
        #expect(fixture.requests().map { "\($0.httpMethod!) \($0.url!.lastPathComponent)" } == [
            "GET login", "GET openSliderCaptcha.htl", "POST verifySliderCaptcha.htl",
            "GET openSliderCaptcha.htl", "POST verifySliderCaptcha.htl", "POST login"
        ])
    }

    @Test func clientCoalescesPreparationCancelsItAndConsumesItOnlyOnce() async throws {
        let fixture = try PreparationFixture(codes: [0])
        defer { fixture.close() }
        let client = try WUSTLoginClient(username: "synthetic-account", sessionConfiguration: fixture.configuration)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { try await client.prepareAuthServerLogin() } }
            try await group.waitForAll()
        }
        #expect(fixture.requests().count == 2)
        await client.cancelAuthServerLoginPreparation()
        try await client.prepareAuthServerLogin()
        #expect(fixture.requests().count == 4)
        try await client.logout()
        try await client.prepareAuthServerLogin()
        #expect(fixture.requests().count == 6)
        await #expect {
            try await client.loginWithAuthServer(password: "synthetic-password", maxSliderAttempts: 1)
        } throws: { ($0 as? WUSTFailure)?.code == .sliderRejected }
        #expect(fixture.requests().count == 7)
        #expect(fixture.requests().allSatisfy { $0.httpMethod != "POST" || $0.url?.lastPathComponent == "verifySliderCaptcha.htl" })
        try await client.prepareAuthServerLogin()
        #expect(fixture.requests().count == 9)
        await client.cancelAuthServerLoginPreparation()
    }

    private func elapsed(_ preparation: AuthServerLoginPreparation) throws -> AuthServerLoginPreparation {
        let first = try #require(preparation.captcha)
        let slider = PreparedSliderCaptcha(challenge: first.challenge, solution: first.solution, payload: first.payload,
            startedAtNanoseconds: DispatchTime.now().uptimeNanoseconds - 2_000_000_000)
        return AuthServerLoginPreparation(loginURL: preparation.loginURL, service: preparation.service,
            html: preparation.html, captcha: slider, createdAt: preparation.createdAt)
    }

    private func decryptedPayload(_ request: URLRequest) throws -> Data {
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let sign = try #require(URLComponents(string: "https://fixture.invalid/?" + body)?.queryItems?.first?.value)
        let input = try #require(Data(base64Encoded: sign))
        let key = Data("0123456789abcdef".utf8)
        let iv = Data(repeating: 0, count: 16)
        var output = Data(count: input.count)
        let capacity = output.count
        var length = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inputBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, 16, ivBytes.baseAddress, inputBytes.baseAddress, input.count,
                            out.baseAddress, capacity, &length)
                    }
                }
            }
        }
        #expect(status == kCCSuccess)
        output.count = length
        return Data(output.dropFirst(64))
    }
}

private struct PreparationFixture {
    let id = UUID().uuidString
    let configuration: URLSessionConfiguration
    let session: URLSession

    init(codes: [Int] = [1]) throws {
        let challenge = try SliderCaptchaTests.challenge()
        let data = try JSONSerialization.data(withJSONObject: ["bigImage": challenge.bigImage,
            "smallImage": challenge.smallImage, "tagWidth": challenge.tagWidth, "yHeight": challenge.yHeight])
        configuration = .ephemeral
        configuration.protocolClasses = [PreparationProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Preparation-Test": id]
        session = URLSession(configuration: configuration)
        PreparationProtocol.register(id, challenge: data, codes: codes)
    }
    func requests() -> [URLRequest] { PreparationProtocol.requests(id) }
    func close() { session.invalidateAndCancel(); PreparationProtocol.remove(id) }
}

private final class PreparationProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        let challenge: Data
        let codes: [Int]
        var requests: [URLRequest] = []
        var forms = 0
        var verifications = 0
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var states: [String: State] = [:]
    static func register(_ id: String, challenge: Data, codes: [Int]) {
        lock.lock(); defer { lock.unlock() }
        states[id] = State(challenge: challenge, codes: codes)
    }
    static func remove(_ id: String) { lock.lock(); defer { lock.unlock() }; states[id] = nil }
    static func requests(_ id: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }; return states[id]?.requests ?? []
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // URLSession can deliver POST bodies as streams to a URLProtocol.
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count == 0 { break }
                guard count > 0 else {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeRawData))
                    return
                }
                body.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = body
        }
        let result = Self.response(for: captured)
        guard let result else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        client?.urlProtocol(self, didReceive: result.0, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    private static func response(for request: URLRequest) -> (HTTPURLResponse, Data)? {
        lock.lock(); defer { lock.unlock() }
        guard let id = request.value(forHTTPHeaderField: "X-Preparation-Test"), var state = states[id],
              let url = request.url else { return nil }
        state.requests.append(request)
        let data: Data
        var responseURL = url
        switch url.lastPathComponent {
        case "openSliderCaptcha.htl": data = state.challenge
        case "verifySliderCaptcha.htl":
            let code = state.codes[min(state.verifications, state.codes.count - 1)]
            state.verifications += 1
            data = Data("{\"errorCode\":\(code)}".utf8)
        case "login" where request.httpMethod == "GET":
            state.forms += 1
            data = Data("""
            <form id="pwdFromId" action="/authserver/login" method="post">
            <input id="pwdEncryptSalt" type="hidden" value="0123456789abcdef">
            <input name="execution" type="hidden" value="fixture-execution-\(state.forms)">
            <input name="_eventId" type="hidden" value="submit"></form>
            """.utf8)
        case "login":
            responseURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
            data = Data()
        default: return nil
        }
        states[id] = state
        return (HTTPURLResponse(url: responseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
    }
}
