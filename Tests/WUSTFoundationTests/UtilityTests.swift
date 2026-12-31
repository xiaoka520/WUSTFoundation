import Foundation
import Testing
@testable import WUSTFoundation
struct UtilityTests {
    @Test func utilitySigningVector() {
        #expect(UtilitySigner.loginSign(phone: "13800138000", authCode: "123456",
                                        tsMs: 1793849886000) == "1e8502705cab835610587ecddbf5600e")
        #expect(UtilitySigner.loginSign(phone: "13800138000", authCode: "1234",
                                        tsMs: 1699999980000) == "045a78715d87195cea6543cbff9a1b72")
    }
    @Test func utilityReadOnly() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UtilityFixture.self]
        let client = UtilityClient(session: URLSession(configuration: config))
        try await client.sendSMS(phone: "fixture", answer: "test", key: "fixture")
        let token = try await client.login(phone: "fixture", sms: "test")
        #expect(String(reflecting: token) == "UtilityCredential(<redacted>)")
        let legacy = try JSONEncoder().encode("fixtureUtility")
        #expect(try JSONDecoder().decode(UtilityCredential.self, from: legacy) == token)
        #expect(try JSONEncoder().encode(token) == legacy)
        let device = try #require(UtilityDevice("https://\(DeviceHosts.utilityLink)/q/1/001234567890123"))
        let info = try await client.fetchDeviceStatus(device, credential: token)
        #expect(info.isDispensing)
        #expect(info.name == nil)
        let detail = try await client.details(device, credential: token)
        #expect(detail.name == "A-1")
        #expect(detail.merchantName == "Campus")
        #expect(!detail.isDispensing)
        #expect(detail.payments == [.wallet, .paymentAgreement])
        #expect(detail.paymentCodes == [91, 21, 99])
    }
    @Test func unknownStatusBlocksStart() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UtilityFixture.self]
        let client = UtilityClient(session: URLSession(configuration: config))
        let device = try #require(UtilityDevice("https://\(DeviceHosts.utilityLink)/q/1/001234567890124"))
        let token = try UtilityCredential(token: "other")
        let result = try await client.details(device, credential: token)
        #expect(result.statusCode == 97 && result.paymentCodes == [91])
        await #expect {
            try await client.startDispensing(device, payment: .wallet, credential: token)
        } throws: { ($0 as? WUSTFailure)?.code == .unavailable }
    }
    @Test func paymentFixtureOnly() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UtilityFixture.self]
        let client = UtilityClient(session: URLSession(configuration: config))
        let device = try #require(UtilityDevice("https://\(DeviceHosts.utilityLink)/q/1/001234567890123"))
        let token = try UtilityCredential(token: "fixtureUtility")
        try await client.startDispensing(device, payment: .wallet, credential: token)
        await #expect {
            try await client.startDispensing(device, payment: .paymentAgreement, credential: token)
        } throws: { ($0 as? WUSTFailure)?.code == .agreementRequired }
        try await client.endDispensing(device, credential: token)
    }
    @Test func malformedOptionalMessagePreservesRejection() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UtilityFixture.self]
        config.httpAdditionalHeaders = ["X-Fixture": "bad-message"]
        let client = UtilityClient(session: URLSession(configuration: config))
        let events = TestLocked<[WUSTDiagnosticEvent]>([])
        await #expect {
            try await WUSTOperation.utilityRead.perform(diagnostics: { event in events.withLock { $0.append(event) } }) {
                try await client.sendSMSCore(phone: "fixture", answer: "12345", key: "key")
            }
        } throws: { ($0 as? WUSTFailure)?.reason == .business(.denied) }
        let recorded = events.withLock { $0 }
        #expect(recorded.contains { $0.failure?.reason == .type })
        #expect(!String(reflecting: recorded).contains("private-fixture"))
    }

    @Test func authenticationFailureDetails() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UtilityFixture.self]
        config.httpAdditionalHeaders = ["X-Fixture": "failure"]
        let client = UtilityClient(session: URLSession(configuration: config))
        do {
            _ = try await client.loginCore(phone: "fixture", sms: "012345")
            Issue.record("Expected login rejection")
        } catch UtilityClient.Failure.authentication(let code, let sendingSMS, let reason) {
            #expect(code == -1 && !sendingSMS)
            #expect(reason == "请升级最新版应用")
        }
        do {
            try await client.sendSMSCore(phone: "fixture", answer: "12345", key: "key")
            Issue.record("Expected SMS rejection")
        } catch UtilityClient.Failure.authentication(_, let sendingSMS, let reason) {
            #expect(sendingSMS && reason == nil)
        }
    }
    @Test func invalidCredentialAndQR() throws {
        #expect(throws: UtilityClient.Failure.self) { try UtilityCredential(token: "a\r\nb") }
        #expect(UtilityDevice("https://\(DeviceHosts.utilityLink).evil.org/q/1/12345678") == nil)
        #expect(UtilityDevice("https://\(DeviceHosts.utilityAPI)/q/1/0012345678")?.id == "0012345678")
    }
}
private final class UtilityFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let data: String
        switch url.path {
        case "/api/v1/acc/login/code" where request.httpMethod == "POST" && request.value(forHTTPHeaderField: "ApplicationType") == "1,1":
            data = "null"
        case "/api/v1/acc/login" where request.httpMethod == "POST"
            && request.value(forHTTPHeaderField: "ApplicationType") == "1,1"
            && request.value(forHTTPHeaderField: "VersionCode") == "3.1.12"
            && request.value(forHTTPHeaderField: "user-agent") == DeviceHosts.utilityAgent
            && hasValidLoginSign(request):
            data = #"{"al":{"token":"fixtureUtility"}}"#
        case "/api/v1/ui/app/dev/status" where request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == "fixtureUtility" && url.query == "did=001234567890123&more=false":
            data = #"{"device":{"gene":{"status":1}}}"#
        case "/api/v1/ui/app/dev/home/1" where url.query == "did=001234567890124":
            data = #"{"prepay":"0","payItems":[{"type":"91"}],"device":{"gene":{"status":"97"}}}"#
        case "/api/v1/ui/app/dev/home/1" where request.httpMethod == "GET"
            && request.value(forHTTPHeaderField: "Authorization") == "fixtureUtility"
            && url.query == "did=001234567890123":
            data = #"{"prepay":false,"payItems":[{"type":91},{"type":21},{"type":99}],"device":{"name":"A-1","ep":{"name":"Campus"},"gene":{"status":0}}}"#
        case "/api/v1/dev/start" where url.query == "did=001234567890123&upgrade=true&ptype=91&rcp=false&cnt=1&args=":
            data = "null"
        case "/api/v1/dev/start" where url.query == "did=001234567890123&upgrade=true&ptype=21&rcp=false&cnt=1&args=":
            data = "null"
        case "/api/v1/dev/end" where url.query == "did=001234567890123&rcp=false":
            data = "null"
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        if url.path == "/api/v1/dev/start" && url.query?.contains("ptype=21") == true {
            client?.urlProtocol(self, didLoad: Data(#"{"code":-88}"#.utf8))
        } else if request.value(forHTTPHeaderField: "X-Fixture") == "bad-message" {
            client?.urlProtocol(self, didLoad: Data(CompatibilitySamples.malformedRejection.utf8))
        } else if request.value(forHTTPHeaderField: "X-Fixture") == "failure" {
            let reason = url.path.hasSuffix("/code") ? "错误 12345" : "请升级最新版应用"
            client?.urlProtocol(self, didLoad: Data("{\"code\":-1,\"msg\":\"\(reason)\"}".utf8))
        } else {
            client?.urlProtocol(self, didLoad: Data("{\"code\":0,\"data\":\(data)}".utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    private func hasValidLoginSign(_ request: URLRequest) -> Bool {
        guard let url = request.url,
              let sign = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                  .queryItems?.first(where: { $0.name == "sign" })?.value,
              let body = request.httpBody ?? streamBody(request.httpBodyStream),
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
              json["openCode"] == nil,
              let phone = json["un"], let sms = json["authCode"] else { return false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return [-30_000, 0, 30_000].contains { offset in
            UtilitySigner.loginSign(phone: phone, authCode: sms,
                                    tsMs: now + Int64(offset)) == sign
        }
    }
    private func streamBody(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
