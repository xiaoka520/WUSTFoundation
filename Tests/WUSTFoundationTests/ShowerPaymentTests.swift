import Foundation
import Testing
import os
@testable import WUSTFoundation
struct ShowerPaymentTests {
    @Test func cashierKeepsServerAmountAndCallbackWithoutExecutingPayment() throws {
        let source = #"{"vcode":"fixture+secret","txamt":"1.23","journo":"fixture-order","payResultUrl":"https://\#(DeviceHosts.laundryWeb)/result?a=1&b=2"}"#
        let url = try ShowerPaymentService.cashierURL(parameters: source)
        #expect(url.host == DeviceHosts.laundryWeb)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(items.first { $0.name == "vcode" }?.value == "fixture+secret")
        #expect(items.first { $0.name == "txamt" }?.value == "1.23")
        #expect(items.first { $0.name == "payResultUrl" }?.value == "https://\(DeviceHosts.laundryWeb)/result?a=1&b=2")
        #expect(ShowerPaymentService.payType == 1501)
    }
    @Test(arguments: ["", "https://other.invalid/?vcode=x", #"{"vcode":"x"}"#, #"{"vcode":"x","journo":"x","txamt":"-1","payResultUrl":"x"}"#])
    func invalidParametersAreNotOpened(_ input: String) {
        #expect(throws: ShowerPaymentError.self) { try ShowerPaymentService.cashierURL(parameters: input) }
    }
    @Test func settlementAndPrepaymentUseCorrectOrderAndFixedCampusPayType() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShowerPaymentProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = ShowerPaymentService(session: session)
        let credential = LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture-token")
        let settlement = try await service.createSettlement(preOrderNo: "fixture-preorder", credential: credential)
        #expect(settlement.orderID == "fixture-formal")
        let payment = try await service.prepareCampusCardPayment(orderID: settlement.orderID!, credential: credential)
        #expect(payment.orderID == "fixture-formal")
        #expect(String(reflecting: payment) == "CampusCardPayment")
    }
    @Test func interruptedSettlementResumesWithOriginalOrder() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShowerPaymentProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let credential = LaundryCredential(userID: "resume", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture-token")
        let service = ShowerPaymentService(session: session)
        await #expect {
            try await service.prepareCampusCardPayment(orderID: "resume-123", credential: credential)
        } throws: { ($0 as? WUSTFailure)?.recovery == .checkResult }
        let snapshot = try await ShowerPaymentService(session: session).fetchPaymentStatus(orderID: "resume-123", credential: credential)
        #expect(snapshot.order.id == "resume-123" && snapshot.order.orderStatus == 3)
        #expect(ShowerPaymentProtocol.interrupted.withLock { $0 } == 1)
    }

    @Test func pendingSettlementIsNotReportedAsPaid() throws {
        let pending = try JSONDecoder().decode(ShowerSettlement.self, from: Data("{}".utf8))
        #expect(pending.orderID == nil)
        #expect(!pending.isPaid)
    }
    @Test func unlockPollsSameMessageAfterEmptyResponse() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShowerPaymentProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let credential = LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture-token")
        let receipt = try JSONDecoder().decode(ShowerUnlockReceipt.self, from: Data(#"{"msgId":"123"}"#.utf8))
        ShowerPaymentProtocol.polls.withLock { $0 = 0 }
        let confirmed = try await ShowerUnlockService(session: session).waitForUnlock(receipt, credential: credential)
        #expect(confirmed)
        #expect(ShowerPaymentProtocol.polls.withLock { $0 } == 2)
    }
    @Test func drinkingWaterUsageQueriesScannedSKU() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShowerPaymentProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let credential = LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture-token")
        let usage = try await ShowerUnlockService(session: session).drinkingWaterUsage(skuID: "12345", credential: credential)
        #expect(usage.statusCode == 5)
        #expect(usage.isEnded)
        #expect(usage.settlementNumber == "fixture-preorder")
    }
    @Test func showerEndsByGoodsIDAndQueriesUsageBySKU() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShowerPaymentProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let credential = LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture-token")
        let service = ShowerUnlockService(session: session)
        #expect(try await service.endShower(goodsID: "98765", credential: credential))
        let usage = try await service.waterUsage(skuID: "12345", credential: credential)
        #expect(usage.isEnded)
        #expect(usage.settlementNumber == "fixture-preorder")
    }
}
private final class ShowerPaymentProtocol: URLProtocol, @unchecked Sendable {
    static let interrupted = OSAllocatedUnfairLock(initialState: 0)
    static let polls = OSAllocatedUnfairLock(initialState: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream, body.isEmpty {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(contentsOf: buffer.prefix(n)) }
        }
        let items = URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems ?? []
        func field(_ key: String) -> String? { items.first { $0.name == key }?.value }
        #expect(request.httpMethod == "POST")
        #expect(request.url?.host == DeviceHosts.laundryAPI)
        #expect(field("token") == "fixture-token")
        let payload: Any
        if request.url?.path == "/pay/unify/prePay", field("orderNo") == "resume-123" {
            Self.interrupted.withLock { $0 += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        } else if request.url?.path == "/order/detail" {
            #expect(field("orderId") == "resume-123")
            payload = ["id": "resume-123", "orderStatus": "3", "orderType": 1]
        } else if request.url?.path == "/machine/msg/sync" {
            #expect(field("msgId") == "123")
            let count = Self.polls.withLock { $0 += 1; return $0 }
            if count == 1 { payload = NSNull() } else { payload = ["state": "OK"] }
        } else if request.url?.path == "/shower/goods/remoteEnd" {
            #expect(field("goodsId") == "98765")
            #expect(field("skuId") == nil)
            payload = true
        } else if request.url?.path == "/goods/shower/sync" {
            #expect(field("skuId") == "12345")
            #expect(field("machineFunctionId") == nil)
            payload = ["status": 5, "amount": "0.12", "identify": "fixture-preorder"]
        } else if request.url?.path == "/order/afterPay/creating" {
            #expect(field("orderNo") == "fixture-preorder")
            #expect(field("afterPayPreOrder") == nil)
            payload = ["orderId": "fixture-formal", "orderStatus": 1]
        } else {
            #expect(request.url?.path == "/pay/unify/prePay")
            #expect(field("orderNo") == "fixture-formal")
            #expect(field("payType") == "1501")
            payload = ["gateway": "campus", "prepayParam": #"{"vcode":"fixture","txamt":"1.23","journo":"fixture-formal","payResultUrl":"https://\#(DeviceHosts.laundryWeb)/result"}"#]
        }
        let data = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": payload])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension ShowerPaymentTests {
    @Test func cashierRejectsBooleanAndOversizedAmounts() throws {
        for value in ["true", "false", "\"1.20junk\"", "\"123456789012345678901234567890123456789\""] {
            let json = #"{"vcode":"x","journo":"x","txamt":\#(value),"payResultUrl":"x"}"#
            #expect(throws: ShowerPaymentError.invalidCashierParameters) {
                try ShowerPaymentService.cashierURL(parameters: json)
            }
        }
    }
}
