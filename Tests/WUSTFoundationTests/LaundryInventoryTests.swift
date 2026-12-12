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
    let known = try await service.fetchInventory(shopID: "saved", shopName: "示例", machineCount: 3)
    #expect(known.shop.name == "示例")
    #expect(known.allDevices?.count == 3)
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
        guard let url = request.url, url.path == "/machineModel/near/machines", fields.contains("shopId=saved"),
              fields.contains("goodsPage=1") || fields.contains("goodsPage=2") else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let items = fields.contains("goodsPage=1")
            ? #"[{"id":"a","name":"北1-1"},{"id":"b","name":"南10-1"}]"#
            : #"[{"id":"b","name":"南10-1"},{"id":"c","name":"南2-1"}]"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":0,"data":{"goodsPage":2,"items":\#(items)}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
