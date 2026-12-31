import Foundation
import Testing
@testable import WUSTFoundation
struct LaundryOrderTests {
    private func service() -> LaundryOrderService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LaundryOrderProtocol.self]
        return LaundryOrderService(session: URLSession(configuration: configuration))
    }
    private var credential: LaundryCredential {
        LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture+token")
    }
    private func account(_ token: String) -> LaundryCredential {
        LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: token)
    }
    @Test func limitedPageSizeStillFindsLateOrder() async throws {
        for scenario in ["limited", "limited-marker"] {
            let api = service()
            let first = try await api.fetchOrders(credential: account(scenario))
            #expect(first.items.count == 2 && first.nextPage == 2)
            let second = try await api.fetchOrders(credential: account(scenario), page: 2)
            #expect(second.items.map(\.id) == ["running-washer"] && second.nextPage == nil)
            let running = try await api.fetchRunningWashers(credential: account(scenario))
            #expect(running.map(\.order.id) == ["running-washer"])
        }
    }

    @Test func changingPagesCannotPublishPartialOrders() async throws {
        LaundrySamples.headChanged.withLock { $0 = false }
        for scenario in ["changed-count", "changed-head"] {
            await #expect { try await service().fetchRunningWashers(credential: account(scenario)) }
                throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
        }
    }

    @Test func livePaginationAndContradictoryCounts() async throws {
        let api = service()
        let noHistory = try await api.fetchOrders(credential: account("no-history"))
        #expect(noHistory.items.isEmpty && noHistory.nextPage == nil)
        let first = try await api.fetchOrders(credential: account("marker"))
        #expect(first.items.count == 10 && first.nextPage == 2)
        let last = try await api.fetchOrders(credential: account("marker"), page: 2)
        #expect(last.items.count == 1 && last.nextPage == nil)
        let empty = try await api.fetchRunningWashers(credential: account("exact"))
        #expect(empty.isEmpty)
        for (token, code) in [("absent", WUSTErrorCode.missing), ("null", .null)] {
            await #expect { try await api.fetchRunningWashers(credential: account(token)) }
                throws: { ($0 as? WUSTFailure)?.code == code }
        }
        for token in ["repeat", "truncated", "oversize"] {
            await #expect { try await api.fetchRunningWashers(credential: account(token)) }
                throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
        }
    }

    @Test func creationTimeUsesBeijingTimeAndToleratesInvalidEntries() async throws {
        let orders = try await service().fetchOrders(credential: credential).items
        #expect(orders.count == 10)
        let expected = Date(timeIntervalSince1970: 1794229200)
        #expect(orders.first?.createdAt == expected)
        #expect(orders.dropFirst().dropLast().allSatisfy { $0.createdAt == nil })
        #expect(orders.last?.createdAt == expected)
        let detail = try await service().fetchOrderDetail(orderID: "running-washer", credential: credential)
        #expect(detail.order.createdAt == expected)
        #expect(detail.remainingSeconds == 142)
    }
    @Test func findsRunningWasherOnLaterPageAndUsesServerClock() async throws {
        let snapshots = try await service().fetchRunningWashers(credential: credential)
        #expect(snapshots.count == 1)
        let snapshot = try #require(snapshots.first)
        #expect(snapshot.order.id == "running-washer")
        #expect(snapshot.remainingSeconds == 142)
        #expect(snapshot.remainingSeconds(at: snapshot.observedAt.addingTimeInterval(10)) == 132)
        #expect(snapshot.remainingSeconds(at: snapshot.observedAt.addingTimeInterval(200)) == 0)
        #expect(snapshot.order.isRunningWasher)
        #expect(snapshot.estimatedCompletionTime == Date(timeIntervalSince1970: 1794229342))
    }
    @Test func completedOrderAndMissingEndTimeHaveNoCountdown() async throws {
        let completed = try await service().fetchOrderDetail(orderID: "completed", credential: credential)
        #expect(completed.remainingSeconds == nil)
        #expect(!completed.order.isRunningWasher)
        let unknown = try await service().fetchOrderDetail(orderID: "unknown-time", credential: credential)
        #expect(unknown.order.isRunningWasher)
        #expect(unknown.estimatedCompletionTime == nil)
        #expect(unknown.remainingSeconds == nil)
    }
    @Test func expiredCredentialRequiresLogin() async throws {
        let expired = LaundryCredential(
            userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "expired"
        )
        await #expect {
            try await service().fetchOrders(credential: expired)
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }
}
private final class LaundryOrderProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == DeviceHosts.laundryAPI }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let url = try #require(request.url)
            let fields: [URLQueryItem]
            if request.httpMethod == "GET" {
                fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            } else {
                var form = URLComponents()
                form.percentEncodedQuery = String(decoding: try bodyData(), as: UTF8.self)
                fields = form.queryItems ?? []
            }
            let token = fields.first { $0.name == "token" }?.value
            let data: [String: Any]
            if token == "absent" { data = ["code": 0] }
            else if token == "null" { data = ["code": 0, "data": NSNull()] }
            else if token == "expired" {
                data = ["code": 2, "data": NSNull()]
            } else {
                guard let token else { throw URLError(.userAuthenticationRequired) }
                switch (request.httpMethod, url.path) {
                case ("GET", "/order/list"):
                    let page = try #require(fields.first { $0.name == "page" }?.value.flatMap(Int.init))
                    let size = try #require(fields.first { $0.name == "pageSize" }?.value.flatMap(Int.init))
                    data = try LaundrySamples.list(scenario: token, page: page, size: size)
                case ("POST", "/order/detail"):
                    let id = fields.first { $0.name == "orderId" }?.value ?? ""
                    var detail = LaundrySamples.order(id: id, status: id == "completed" ? 3 : 2)
                    if id != "unknown-time" { detail["completeTime"] = "2026-11-09 21:02:22" }
                    data = ["code": 0, "data": detail]
                default:
                    throw URLError(.unsupportedURL)
                }
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                "Content-Type": "application/json", "Date": "Mon, 09 Nov 2026 13:00:00 GMT"
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: data))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    private func bodyData() throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
}
