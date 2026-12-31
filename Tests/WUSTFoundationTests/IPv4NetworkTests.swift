import Foundation
import Testing
@testable import WUSTFoundation

struct IPv4NetworkTests {
    @Test func tunnelOnlyAcceptsSchoolAndApprovedChaoxingHTTPSDestinations() {
        #expect(IPv4TunnelConnection.target("CONNECT bkjx.wust.edu.cn:443 HTTP/1.1\r\nHost: bkjx.wust.edu.cn") == "bkjx.wust.edu.cn")
        for host in ChaoxingInbox.hosts {
            #expect(IPv4TunnelConnection.target("CONNECT \(host):443 HTTP/1.1") == host)
        }
        for target in ["other.chaoxing.com:443", "notice.chaoxing.com.evil.invalid:443", "evil.invalid:443", "wust.edu.cn.evil.invalid:443", "127.0.0.1:443",
                       "bkjx.wust.edu.cn:80", "secret@bkjx.wust.edu.cn:443", "bkjx.wust.edu.cn:443?token=secret"] {
            #expect(IPv4TunnelConnection.target("CONNECT \(target) HTTP/1.1") == nil)
        }
        #expect(IPv4TunnelConnection.target("GET https://bkjx.wust.edu.cn/ HTTP/1.1") == nil)
    }

    @Test func IPv6OptInKeepsCallerProxyAndDefaultDoesNotOverwriteIt() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPSProxy": "127.0.0.1", "HTTPSPort": 1]
        #expect {
            _ = try WUSTLoginClient(username: "synthetic", sessionConfiguration: configuration)
        } throws: { ($0 as? WUSTFailure)?.reason == .configuration(.conflictingProxyConfiguration) }
        _ = try WUSTLoginClient(username: "synthetic", sessionConfiguration: configuration, allowsIPv6: true)
    }

    @Test func IPv4ConnectionKeepsCallerNetworkCostRestrictions() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = false
        configuration.allowsConstrainedNetworkAccess = false
        let parameters = IPv4NetworkPolicy(configuration).parameters()
        #expect(parameters.prohibitedInterfaceTypes == [.cellular])
        #expect(parameters.prohibitExpensivePaths)
        #expect(parameters.prohibitConstrainedPaths)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_IPV4_PROBE"] == "1"))
    func nextAnonymousReadUsesNewTunnelAfterListenerStops() async throws {
        let client = try WUSTLoginClient(username: "synthetic")
        let old = try #require(await client.ipv4Tunnel)
        old.stop()
        let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
        await #expect(throws: URLError.self) {
            try await client.withSiteSession { try await $0.data(from: url) }
        }
        let replacement = try #require(await client.ipv4Tunnel)
        try #require(replacement !== old)
        let (_, response) = try await client.withSiteSession { try await $0.data(from: url) }
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(replacement.connectionCount > 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_IPV4_PROBE"] == "1"))
    func stoppedTunnelDoesNotFallBackToUnrestrictedNetworking() async throws {
        let tunnel = try IPv4Tunnel()
        let configuration = URLSessionConfiguration.ephemeral
        try tunnel.apply(to: configuration)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        tunnel.stop()
        var request = URLRequest(url: URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!)
        request.timeoutInterval = 5
        await #expect(throws: URLError.self) { try await session.data(for: request) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_IPV4_PROBE"] == "1"))
    func anonymousHTTPSPreservesHostnameAndCookieProcessing() async throws {
        let tunnel = try IPv4Tunnel()
        defer { tunnel.stop() }
        let configuration = URLSessionConfiguration.ephemeral
        try tunnel.apply(to: configuration)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!)
        request.timeoutInterval = 20
        let (_, response) = try await session.data(for: request)
        #expect(tunnel.connectionCount > 0)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.url?.scheme == "https")
        #expect(http.url?.host == "bkjx.wust.edu.cn")
        #expect(http.statusCode == 200)
        #expect(configuration.httpCookieStorage?.cookies(for: request.url!)?.isEmpty == false)
        print("IPv4 anonymous probe: status=\(http.statusCode), HTTPS hostname and cookie checks passed")
    }
}
