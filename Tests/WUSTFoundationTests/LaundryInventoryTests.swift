import Foundation
import Testing
import WUSTFoundation
@Test func inventoryByShopIDUsesOnlyDevicePages() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [InventoryProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let service = LaundryDeviceService(session: session)
    let inventory = try await service.fetchInventory(shopID: "saved")
    #expect(inventory.shop.id == "saved")
    #expect(inventory.availableDevices.map(\.name) == ["南2-1", "南10-1", "北1-1"])
    #expect(inventory.allDevices == nil)
    #expect(inventory.shop.machineCount == nil)
}
@Test func washerStatusIncludesPublicEstimatesOnlyForRunningMachines() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [InventoryProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let service = LaundryDeviceService(session: session)
    let inventory = try await service.fetchWasherStatus(shopID: " saved ", shopName: "校园")
    let devices = try #require(inventory.allDevices)
    #expect(inventory.shop.name == "校园")
    #expect(inventory.shop.machineCount == 4)
    #expect(inventory.shop.freeMachine == 1)
    #expect(inventory.availableDevices.map(\.id) == ["1"])
    #expect(devices.map(\.id) == ["1", "2", "3", "4"])
    #expect(devices.map(\.workStatus) == [10, 20, 40, 20])
    #expect(devices.map(\.expectedEndTime) == [nil, "11:14", nil, nil])
    #expect(devices.map(\.remainingTimeText) == [nil, "35秒", nil, nil])
}
@Test func inventoryReportsMalformedStateWithoutLeakingValues() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [InventoryProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let service = LaundryDeviceService(session: session)
    await #expect {
        try await service.fetchWasherStatus(shopID: "malformed")
    } throws: { error in
        guard let failure = error as? WUSTFailure else { return false }
        return failure.reason == .format && failure.fieldPath == ["data", "items", "?", "deviceWorkStatus"]
            && !String(reflecting: failure).contains("sentinel")
    }
}

private final class InventoryProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: 1024)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let fields = String(decoding: body, as: UTF8.self).split(separator: "&")
        if fields.contains("shopId=malformed"), let url = request.url {
            let data = CompatibilitySamples.invalidState
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(data.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let url = request.url, fields.contains("shopId=saved"),
              fields.contains("goodsPage=1") || fields.contains("goodsPage=2") else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let items: String
        switch url.path {
        case "/machineModel/near/machines":
            items = fields.contains("goodsPage=1")
                ? #"[{"id":"a","name":"北1-1"},{"id":"b","name":"南10-1"}]"#
                : #"[{"id":"b","name":"南10-1"},{"id":"c","name":"南2-1"}]"#
        case "/appointNew/near/newMachines":
            #expect(fields.contains("machineTypeId=00"))
            #expect(fields.contains("orgId=0"))
            #expect(!fields.contains { $0.hasPrefix("token=") })
            items = fields.contains("goodsPage=1") ? """
            [{"goodsId":"2","goodsName":"南楼1-2","deviceWorkStatus":"20","expectEndTime":"11:14","endUseTimeValue":"35秒"},
             {"goodsId":1,"goodsName":"南楼1-1","deviceWorkStatus":10,"expectEndTime":null,"endUseTimeValue":""}]
            """ : """
            [{"goodsId":1,"goodsName":"南楼1-1","deviceWorkStatus":10},
             {"goodsId":3,"goodsName":"北1-1","deviceWorkStatus":40,"expectEndTime":"11:15","endUseTimeValue":"1分钟"},
             {"goodsId":4,"goodsName":"北1-2","deviceWorkStatus":20,"expectEndTime":"24:61","endUseTimeValue":""}]
            """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":"0","data":{"goodsPage":2,"items":\#(items)}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
