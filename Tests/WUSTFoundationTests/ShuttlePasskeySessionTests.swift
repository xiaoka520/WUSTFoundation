import CryptoKit
import Foundation
import Testing
@testable import WUSTFoundation

private final class ShuttlePasskeyProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var targets: [String] = []
    nonisolated(unsafe) private static var ticketRequests: [String] = []
    nonisolated(unsafe) private static var onConfirmation: (@Sendable () -> Void)?
    static func reset() { lock.withLock { targets = []; ticketRequests = []; onConfirmation = nil } }
    static func holdConfirmation(_ callback: @escaping @Sendable () -> Void) {
        lock.withLock { onConfirmation = callback }
    }
    static var exchanges: [String] { lock.withLock { ticketRequests } }
    static var services: [String] { lock.withLock { targets } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var final = url
        let data: Data
        if url.path == "/authserver/startAssertion" {
            data = Data(#"{"result":{"request":{"requestId":"fixture","publicKeyCredentialRequestOptions":{"challenge":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE","rpId":"auth.wust.edu.cn","allowCredentials":[{"type":"public-key","id":"AQID"}]}}}}"#.utf8)
        } else if url.path == "/authserver/login" {
            let service = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "service" }!.value!
            if request.httpMethod == "POST" {
                Self.lock.withLock { Self.targets.append(service) }
                final = URL(string: service)!
                data = Data("<html>service landing</html>".utf8)
            } else {
                if !Self.services.isEmpty {
                    let notify = Self.lock.withLock {
                        Self.ticketRequests.append(service)
                        return Self.onConfirmation
                    }
                    if let notify { notify(); return }
                }
                data = Data("""
                <form id="pwdFromId" method="post" action="/authserver/login">
                <input id="pwdEncryptSalt" value="0123456789abcdef">
                <input type="hidden" name="execution" value="fixture">
                <input type="hidden" name="_eventId" value="submit"></form>
                <div id="fidoLoginDiv"><form method="post" action="/authserver/login">
                <input type="hidden" name="execution" value="fixture">
                <input type="hidden" name="_eventId" value="submit">
                <input type="hidden" name="cllt" value="fidoLogin"></form></div>
                """.utf8)
            }
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let response = HTTPURLResponse(url: final, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct ShuttlePasskeySessionTests {
    init() { ShuttlePasskeyProtocol.reset() }
    private func client() throws -> WUSTLoginClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShuttlePasskeyProtocol.self]
        return try WUSTLoginClient(username: "fixture-account", sessionConfiguration: configuration, allowsIPv6: true)
    }
    private static func assertion(_ request: AuthServerPasskeyRequest) throws -> AuthServerPasskeyAssertion {
        var authenticator = Data(SHA256.hash(data: Data(request.relyingPartyID.utf8)))
        authenticator.append(contentsOf: [5, 0, 0, 0, 0])
        let client: [String: Any] = ["type": "webauthn.get", "origin": "https://auth.wust.edu.cn",
                                   "challenge": AuthServerPasskeyService.encode(request.challenge)]
        return AuthServerPasskeyAssertion(credentialID: Data([1, 2, 3]), authenticatorData: authenticator,
            clientDataJSON: try JSONSerialization.data(withJSONObject: client), signature: Data([1]))
    }
    @Test(arguments: [SchoolLoginDestination.teaching, .campusShuttle, .library, .secondClass, .personalCenter])
    func verifiesSchoolIdentityAfterPortalAuthentication(_ destination: SchoolLoginDestination) async throws {
        let client = try client()
        // Landing pages alone have no authenticated cookies in this fixture: both services must
        // be visited in the right order, but they must still fail final identity validation.
        await #expect(throws: UndergraduateAuthServiceError.teachingCookieNotReceived) {
            try await client.loginWithPasskey(binding: .init(userID: "fixture-user", deviceID: "fixture-device"),
                destination: destination, authenticate: { try Self.assertion($0) })
        }
        let teaching = SchoolLoginDestination.teaching.serviceURL.absoluteString
        let target = destination.serviceURL.absoluteString
        #expect(ShuttlePasskeyProtocol.services == [target])
        #expect(ShuttlePasskeyProtocol.exchanges == (destination == .teaching ? [] : [teaching]))
    }
    @Test func cancellationDuringSchoolConfirmationDoesNotAdoptThePortalSession() async throws {
        let client = try client()
        let (events, sender) = AsyncStream<Void>.makeStream()
        ShuttlePasskeyProtocol.holdConfirmation { sender.finish() }
        let task = Task {
            defer { sender.finish() }
            return try await client.loginWithPasskey(binding: .init(userID: "fixture-user", deviceID: "fixture-device"),
                destination: .campusShuttle, authenticate: { try Self.assertion($0) })
        }
        for await _ in events {}
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ShuttlePasskeyProtocol.exchanges.count == 1)
        #expect(ShuttlePasskeyProtocol.services == [SchoolLoginDestination.campusShuttle.serviceURL.absoluteString])
        await #expect { try await client.fetchStudentInfo() } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }
}
