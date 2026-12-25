import Foundation
import Testing
import WUSTFoundation

private func checkoutService() -> UJingDiscovery {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CheckoutProtocol.self]
    return UJingDiscovery(session: URLSession(configuration: config))
}

private let sampleQR = "http://app.littleswan.com/u_download.html?type=Ujing&uuid=example"

@Test func ujingCheckoutFromQRToConfirmation() async throws {
    let api = checkoutService(), token = try UJingCredential(token: "demo")
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    #expect(washer.programs.map(\.priceFen) == [250])
    let mode = try #require(washer.programs.first)
    let id = try await api.createWasherOrder(washer: washer, program: mode, credential: token)
    let bill = try await api.fetchBill(orderID: id, washer: washer, credential: token)
    #expect(bill.amountFen == 250 && !bill.paid)
    let action = try await api.prepareAlipay(bill: bill, credential: token)
    guard case .openCashier = action else { Issue.record("Missing cashier"); return }
    #expect(!String(reflecting: action).contains("sign="))
    #expect(try await api.isPaymentConfirmed(orderID: id, credential: token))
}

@Test func ujingCheckoutRejectsForeignCodesAndMismatchedAmount() async throws {
    let api = checkoutService(), token = try UJingCredential(token: "demo")
    await #expect(throws: UJingCheckoutError.invalidCode) {
        try await api.scanWasher(qrCode: "https://example.org/", credential: token)
    }
    let washer = try await api.scanWasher(qrCode: sampleQR, credential: token)
    let bill = try await api.fetchBill(orderID: "2", washer: washer, credential: token)
    await #expect(throws: UJingCheckoutError.mismatch) {
        try await api.prepareAlipay(bill: bill, credential: token)
    }
}

private final class CheckoutProtocol: URLProtocol, @unchecked Sendable {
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
        case "/api/v1/orders/1/detail": data = #"{"orderId":"1","deviceId":"A","payPrice":2.5,"payFlag":0}"#
        case "/api/v1/orders/2/detail": data = #"{"orderId":"2","deviceId":"A","payPrice":"3.50","payFlag":0}"#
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
