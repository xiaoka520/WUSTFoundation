import Foundation
import Testing
@testable import WUSTFoundation

struct LoginTransportMetricsTests {
    @Test func addressFamilyNeverReturnsTheAddress() {
        for (input, expected) in [("192.0.2.1", LoginTransportMetrics.AddressFamily.ipv4),
                                  ("2001:db8::1", .ipv6), ("::ffff:192.0.2.1", .ipv6),
                                  ("untrusted-text", .unknown), ("", .unknown)] {
            let family = LoginTransportMetrics.addressFamily(input)
            #expect(family == expected)
            #expect(!String(reflecting: family).contains(input.isEmpty ? "untrusted-text" : input))
        }
        #expect(LoginTransportMetrics.addressFamily(nil) == .unknown)
    }

    @Test func absentAndReversedTimingsRemainUnknown() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(LoginTransportMetrics.duration(start, start.addingTimeInterval(0.5)) == 500)
        #expect(LoginTransportMetrics.duration(start, nil) == nil)
        #expect(LoginTransportMetrics.duration(nil, start) == nil)
        #expect(LoginTransportMetrics.duration(start, start.addingTimeInterval(-1)) == nil)
        #expect(LoginTransportMetrics.protocolName("h2") == "h2")
        #expect(LoginTransportMetrics.protocolName("synthetic-secret") == "unknown")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_ANONYMOUS_TRANSPORT_PROBE"] == "1"))
    func anonymousTeachingEntryReportsActualTransport() async throws {
        let recorder = TransportRecorder()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!)
        request.timeoutInterval = 20
        let (_, response) = try await session.data(for: request,
            delegate: AuthServerRedirectPolicy(authenticationHost: "auth.wust.edu.cn", diagnostics: { recorder.record($0) }))
        #expect(response is HTTPURLResponse)
        for _ in 0..<100 {
            if !recorder.events().isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let events = recorder.events()
        #expect(!events.isEmpty)
        for event in events {
            let transport = try #require(event.transport)
            #expect(event.stage == .transportMetrics)
            #expect(event.host != nil)
            #expect(event.path?.contains("?") == false)
            #expect(event.bodyPreview == nil)
            print("anonymous transport: host=\(event.host ?? "unknown") path=\(event.path ?? "unknown") status=\(event.statusCode ?? 0) family=\(transport.addressFamily.rawValue) proxy=\(transport.isProxyConnection) reused=\(transport.isReusedConnection)")
        }
    }
}

private final class TransportRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [LoginSessionDiagnostic] = []
    func record(_ event: LoginSessionDiagnostic) {
        guard event.transport != nil else { return }
        lock.withLock { values.append(event) }
    }
    func events() -> [LoginSessionDiagnostic] { lock.withLock { values } }
}
