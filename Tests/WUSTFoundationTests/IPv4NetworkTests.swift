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

#if os(macOS)
extension IPv4NetworkTests {
    /// Opt-in anonymous field check. Create "second" and "restored" markers in a
    /// private temporary directory after each confirmed change of network.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_ROAM_DIR"] != nil))
    func anonymousReadAcrossNetworkChange() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["WUST_ROAM_DIR"])
        let base = URL(fileURLWithPath: path, isDirectory: true)
        let client = try WUSTLoginClient(username: "synthetic")
        let endpoint = try #require(URL(string: "https://bkjx.wust.edu.cn/jsxsd/"))
        for stage in ["first", "second", "restored"] {
            let marker = base.appendingPathComponent(stage)
            if stage != "first" {
                for _ in 0..<1200 {
                    if FileManager.default.fileExists(atPath: marker.path) { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                try #require(FileManager.default.fileExists(atPath: marker.path))
            }
            let start = Date()
            let tunnel = await client.ipv4Tunnel
            let before = tunnel?.connectionCount ?? 0
            async let reference = Self.anonymousReference(endpoint)
            var result: String
            do {
                let status = try await client.withSiteSession { session in
                    let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    let response = try await HTTPTransport().send(request, using: session, replay: .readOnly)
                    try ParsingDiagnostics.inspectPage(response.data)
                    return response.http.statusCode
                }
                result = String(status)
            } catch {
                let code = (error as? URLError)?.errorCode
                result = code.map(String.init) ?? WUSTOperation.transport.failure(for: error).code.rawValue
            }
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let count = (tunnel?.connectionCount ?? 0) - before
            let report = await "sdk=\(result) ms=\(elapsed) connections=\(count) direct=\(reference)"
            try Data(report.utf8).write(to: marker.appendingPathExtension("result"), options: .atomic)
            #expect(result == "200", "Stage: \(stage)")
        }
    }

    private static func anonymousReference(_ url: URL) async -> String {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 8))
            return String((response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { return String((error as NSError).code) }
    }
}
#endif

extension IPv4NetworkTests {
    @Test func sameInterfaceWithDifferentGatewayRetiresOldRoute() {
        let initial = IPv4Route(usable: true, gateways: [.hostPort(host: "192.0.2.1", port: .any)], interfaces: [1])
        let changed = IPv4Route(usable: true, gateways: [.hostPort(host: "192.0.2.2", port: .any)], interfaces: [1])
        let lost = IPv4Route(usable: false, gateways: [], interfaces: [])
        #expect(!initial.invalidated(by: initial))
        #expect(initial.invalidated(by: changed))
        #expect(changed.invalidated(by: initial))
        #expect(initial.invalidated(by: lost))
        #expect(!lost.invalidated(by: changed))
    }
}
