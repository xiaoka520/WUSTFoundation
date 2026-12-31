import Foundation
import Testing
@testable import WUSTFoundation
private func checkoutService() -> SmartLaundryDiscovery {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CheckoutProtocol.self]
    return SmartLaundryDiscovery(session: URLSession(configuration: config))
}
private let sampleQR = "http://\(DeviceHosts.washerLink)/u_download.html?type=\(DeviceHosts.washerType)&uuid=example"
@Test func smartLaundryCheckoutFromQRToConfirmation() async throws {
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    #expect(washer.programs.map(\.priceFen) == [250])
    let mode = try #require(washer.programs.first)
    let id = try await api.createWasherOrder(washer: washer, program: mode, credential: token)
    let bill = try await api.fetchBill(orderID: id, washer: washer, credential: token)
    #expect(bill.amountFen == 250 && !bill.paid)
    let action = try await api.prepareWalletPayment(bill: bill, credential: token)
    guard case .openCashier = action else { Issue.record("Missing cashier"); return }
    #expect(!String(reflecting: action).contains("sign="))
    #expect(try await api.isPaymentConfirmed(orderID: id, credential: token))
}
@Test func smartLaundryCheckoutRejectsForeignCodesAndMismatchedAmount() async throws {
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    await #expect {
        try await api.scanWasher(qrCode: "https://example.org/", credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .input }
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "2", washer: washer, credential: token)
    await #expect {
        try await api.prepareWalletPayment(bill: bill, credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
}
private final class CheckoutProtocol: URLProtocol, @unchecked Sendable {
    static let attempts = TestLocked((arguments: 0, queries: 0))
    static let cancellations = TestLocked(0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer demo")
        let data: String
        switch url.path {
        case "/api/v1/devices/scanWasherCode":
            #expect(request.httpMethod == "POST")
            data = #"{"result":{"deviceId":"A","createOrderEnabled":true}}"#
        case "/api/v1/app/washer/devices/program/info":
            data = #"{"deviceId":"A","deviceTypeId":1,"storeId":"B","storeName":"示例","deviceNo":"02","deviceWashModel":[{"workModelId":1,"workModelName":"标准","basePrice":300,"promotionPrice":250},{"workModelId":2,"workModelName":"隐藏","basePrice":500,"hide":1}]}"#
        case "/api/v1/orders/create":
            #expect(request.httpMethod == "POST")
            data = #"{"orderId":1}"#
        case "/api/v1/orders/5/detail", "/api/v1/orders/6/detail":
            let id = url.deletingLastPathComponent().lastPathComponent
            data = #"{"orderId":"\#(id)","orderNo":"number","deviceId":"A","payPrice":1.6,"status":10,"payFlag":0}"#
        case "/api/v1/orders/7/detail":
            let paid = Self.attempts.withLock { $0.queries >= 2 }
            data = #"{"orderId":7,"deviceId":"A","payPrice":"0.01","status":10,"payFlag":\#(paid ? 1 : 0)}"#
        case "/api/v1/orders/9/detail":
            data = #"{"orderId":9,"deviceId":"A","payPrice":"1.00","status":10,"payFlag":0}"#
        case "/api/v1/payment/methods" where query.contains(URLQueryItem(name: "orderId", value: "9")):
            data = #"{"channels":null}"#
        case "/api/v1/orders/10/detail":
            data = #"{"orderId":10,"deviceId":"A","payPrice":"1.00","payFlag":0}"#
        case "/api/v1/orders/11/detail":
            data = #"{"orderId":11,"deviceId":"A","payPrice":"1.00","status":10,"payFlag":null}"#
        case "/api/v1/orders/12/detail":
            data = #"{"orderId":12,"deviceId":"A","payPrice":"1.00","status":10,"payFlag":0,"deviceWashModelId":true}"#
        case "/api/v1/orders/8/detail":
            data = #"{"orderId":8,"deviceId":"A","payPrice":true,"status":10,"payFlag":0}"#
        case "/api/v1/payment/arguments" where query.contains(URLQueryItem(name: "orderId", value: "7")):
            Self.attempts.withLock { $0.arguments += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        case "/api/v1/app/payment/7/lastPayStatus":
            let count = Self.attempts.withLock { $0.queries += 1; return $0.queries }
            data = count == 1 ? #"{"status":1}"# : #"{"status":3}"#
        case "/api/v1/orders/1/detail": data = #"{"orderId":"1","deviceId":"A","payPrice":2.5,"status":10,"payFlag":0}"#
        case "/api/v1/orders/2/detail": data = #"{"orderId":"2","deviceId":"A","payPrice":"3.50","status":10,"payFlag":0}"#
        case "/api/v1/orders/3/detail", "/api/v1/orders/4/detail":
            let id = url.deletingLastPathComponent().lastPathComponent
            let initial = query.contains { $0.name == "additional" }
            let cancelled = Self.cancellations.withLock { $0 > 0 }
            let status = initial ? 17 : (id == "3" ? 20 : (cancelled ? 53 : 10))
            data = #"{"orderId":"\#(id)","deviceId":"A","payPrice":"1.00","status":\#(status),"payFlag":0}"#
        case "/api/v1/orders/4/cancel":
            #expect(request.httpMethod == "POST")
            Self.cancellations.withLock { $0 += 1 }
            data = "null"
        case "/api/v1/payment/methods" where query.contains(where: { $0.value == "3" || $0.value == "4" }):
            data = #"{"channels":[{"channel":"alipay","jumpToAliMini":true}]}"#
        case "/api/v1/payment/methods" where query.contains(where: { $0.value == "5" || $0.value == "6" }):
            data = #"{"channels":[{"channel":"alipayF2F","branchType":0,"jumpToAliMini":true}]}"#
        case "/api/v1/payment/arguments" where query.contains(URLQueryItem(name: "channel", value: "alipayF2F")):
            #expect(query.contains(URLQueryItem(name: "alipayF2FNoAds", value: "true")))
            #expect(query.contains(URLQueryItem(name: "branchType", value: "0")))
            let auth = "https://\(DeviceHosts.walletAuthorization)/oauth2/publicAppAuthorize.htm?orderId=5&deviceId=A&orderNo=number&redirect_uri=https://\(DeviceHosts.washerCallback)/static/commonWasher/index.html"
            var outer = URLComponents(string: "alipays://platformapi/startApp?appId=20000042&actionType=WebView&followType=PUBLIC")!
            outer.queryItems = (outer.queryItems ?? []) + [URLQueryItem(name: "url", value: auth)]
            data = #"{"url":"\#(outer.string!)"}"#
        case "/api/v1/payment/methods": data = #"{"channels":[{"channel":"alipay","branchType":2}]}"#
        case "/api/v1/payment/arguments":
            #expect(!query.contains { $0.name == "chooseSign" })
            #expect(query.contains(URLQueryItem(name: "branchType", value: "2")))
            data = #"{"payInfo":{"orderInfo":"biz_content=%7B%22total_amount%22%3A%222.50%22%7D&sign=test"}}"#
        case "/api/v1/app/payment/1/lastPayStatus": data = #"{"status":"3"}"#
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"code\":0,\"data\":\(data)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
@Test func smartLaundryWasherLabelSelection() async throws {
    let link = "https://\(DeviceHosts.washerCode)/ucqrc/index.html?cd=774903240220000001"
    let other = "https://example.org/label"
    #expect(try SmartLaundryDiscovery.washerQRCode(from: [other, link, link]) == link)
    for candidates in [[link, sampleQR], [other], [link + "&cd=2"], [link + "a"],
                       [link.replacingOccurrences(of: ".cn/", with: ".cn.example.org/")]] {
        #expect {
            try SmartLaundryDiscovery.washerQRCode(from: candidates)
        } throws: { ($0 as? WUSTFailure)?.code == .input }
    }
    let washer = try await checkoutService().scanWasher(qrCode: link, credential: SmartLaundryCredential(token: "demo"))
    #expect(washer.deviceID == "A")
}
@Test func smartLaundryCheckoutMiniProgramKeepsBillAndRechecksCancellation() async throws {
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "3", washer: washer, credential: token)
    #expect(bill.pending && !bill.canPayDirectly && bill.amountFen == 100)
    await #expect {
        try await api.prepareWalletPayment(bill: bill, credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .unavailable }
    await #expect {
        try await api.cancelWasherOrder(bill: bill, credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
}
@Test func smartLaundryCheckoutCancelOnce() async throws {
    CheckoutProtocol.cancellations.withLock { $0 = 0 }
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "4", washer: washer, credential: token)
    try await api.cancelWasherOrder(bill: bill, credential: token)
    let count = CheckoutProtocol.cancellations.withLock { $0 }
    #expect(count == 1)
}
@Test func smartLaundryCheckoutF2FMatchesReservation() async throws {
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "5", washer: washer, credential: token)
    guard case .openWalletURL = try await api.prepareWalletPayment(bill: bill, credential: token) else {
        Issue.record("Expected washer cashier")
        return
    }
    let other = try await api.fetchBill(orderID: "6", washer: washer, credential: token)
    await #expect {
        try await api.prepareWalletPayment(bill: other, credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
}

@Test func paymentTimeoutAndStaleBillOnlyQueryOriginalOrder() async throws {
    CheckoutProtocol.attempts.withLock { $0 = (0, 0) }
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "7", washer: washer, credential: token)
    #expect(bill.amountFen == 1)
    guard case .checkStatus = try await api.prepareWalletPayment(bill: bill, credential: token) else {
        Issue.record("Expected status query after timeout")
        return
    }
    #expect(try await !api.isPaymentConfirmed(orderID: bill.orderID, credential: token))
    #expect(try await api.isPaymentConfirmed(orderID: bill.orderID, credential: token))
    guard case .checkStatus = try await api.prepareWalletPayment(bill: bill, credential: token) else {
        Issue.record("Already paid bill reopened")
        return
    }
    let counts = CheckoutProtocol.attempts.withLock { $0 }
    #expect(counts.arguments == 1 && counts.queries == 2)
    await #expect(throws: WUSTFailure.self) {
        try await api.fetchBill(orderID: "8", washer: washer, credential: token)
    }
}

@Test func orderScalarsKeepPrecisionAndRejectMalformedValues() throws {
    let api = checkoutService()
    #expect(api.integer("9007199254740993") == 9007199254740993)
    #expect(api.integer(true) == nil && api.boolean(2) == nil)
    #expect(api.boolean("TRUE") == true && api.boolean("0") == false)
    for timestamp in ["1700000000", "\"1700000000000\"", "\"2023-11-14T22:13:20Z\""] {
        let json = #"{"id":9007199254740993,"orderType":"1","orderStatus":"999","payPrice":"0.01","createTime":\#(timestamp),"extra":false}"#
        let order = try JSONDecoder().decode(LaundryOrder.self, from: Data(json.utf8))
        #expect(order.createdAt == Date(timeIntervalSince1970: 1700000000))
        #expect(order.orderStatus == 999 && !order.isRunningWasher)
        #expect(order.id == "9007199254740993" && order.payPrice == Decimal(string: "0.01"))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LaundryOrder.self, from: Data(json.replacingOccurrences(of: "999", with: "").utf8))
        }
    }
}

@Test func malformedPromotionOrDuplicateModeCannotSelectAnotherPrice() throws {
    let api = checkoutService()
    var mode: [String: Any] = ["workModelId": "1", "workModelName": "示例", "basePrice": "300"]
    #expect(try api.parsePrograms([mode]).first?.priceFen == 300)
    #expect(throws: WUSTFailure.self) { try api.parsePrograms([mode, mode]) }
    for invalid in [true, "invalid", -1, 2.5] as [Any] {
        mode["promotionPrice"] = invalid
        #expect { try api.parsePrograms([mode]) } throws: {
            ($0 as? WUSTFailure)?.fieldPath == ["promotionPrice"]
        }
    }
}

@Test func conflictingOrderChangesAreRejectedAcrossClients() async throws {
    let token = try SmartLaundryCredential(token: "demo")
    let other = try SmartLaundryCredential(token: "separate")
    let api = checkoutService()
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "1", washer: washer, credential: token)
    let key = DeviceMutations.Resource.order(bill.orderID)
    let isolated = try SmartLaundryCredential(token: "isolated")
    try await DeviceMutations.shared.perform(key, for: isolated) {
        try await DeviceMutations.shared.perform(key, for: other) {}
        await #expect {
            try await checkoutService().prepareWalletPayment(bill: bill, credential: isolated)
        } throws: { ($0 as? WUSTFailure)?.code == .busy }
        await #expect {
            try await api.cancelWasherOrder(bill: bill, credential: isolated)
        } throws: { ($0 as? WUSTFailure)?.code == .busy }
    }
    try await DeviceMutations.shared.perform(key, for: isolated) {}
}

@Test func paymentMethodFailureKeepsOriginalBill() async throws {
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "9", washer: washer, credential: token)
    #expect(bill.pending && !bill.canPayDirectly && bill.amountFen == 100)
    let failure = try #require(bill.paymentMethodFailure)
    #expect(failure.reason == .null)
    #expect(failure.fieldPath == ["data", "channels"])
    #expect(failure.operation == .laundryOrder && failure.submissionOutcome == nil)
    await #expect { try await api.prepareWalletPayment(bill: bill, credential: token) } throws: {
        guard let change = $0 as? WUSTFailure else { return false }
        return change.operation == .laundryChange && change.submissionOutcome == .notSubmitted
            && change.reason == failure.reason && change.fieldPath == failure.fieldPath
            && change.diagnosticID == failure.diagnosticID
    }
}

@Test func malformedBillCannotSilentlyBecomeInactive() async throws {
    let api = checkoutService(), token = try SmartLaundryCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let cases: [(String, String, WUSTFailureReason)] = [
        ("8", "payPrice", .type), ("10", "status", .missing),
        ("11", "payFlag", .null), ("12", "deviceWashModelId", .type)
    ]
    for (order, field, reason) in cases {
        await #expect { try await api.fetchBill(orderID: order, washer: washer, credential: token) } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.fieldPath == ["data", field] && failure.reason == reason
        }
    }
}
