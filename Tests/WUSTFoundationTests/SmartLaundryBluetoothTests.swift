import Foundation
import Testing
@testable import WUSTFoundation
@MainActor private final class FakeWasher: WasherLink {
    var writes = [WasherField]()
    var connected = false
    var closed = false
    func connect(_ target: WasherTarget) async throws {
        #expect(target.matches(Data([99,1,2,3,4,5,6])))
        #expect(target.matches(Data([6,5,4,3,2,1])))
        #expect(!target.matches(Data([0,0,0,0,5,6])))
        connected = true
    }
    func supports(_ field: WasherField) -> Bool { true }
    func read(_ field: WasherField) async throws -> Data { Data([1]) }
    func write(_ data: Data, to field: WasherField) async throws {
        if field == .acknowledge { #expect(data == Data([3,1,1,1,0])) }
        if field == .mode { #expect(data == Data([0xAE])) }
        writes.append(field)
    }
    func subscribe(_ field: WasherField) async throws {}
    func receive() async throws -> Data { Data([3,1,1,1,99]) }
    func close() { closed = true }
}
private func radioService() -> SmartLaundryDiscovery {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RadioProtocol.self]
    return SmartLaundryDiscovery(session: URLSession(configuration: config))
}
@Suite(.serialized)
struct SmartLaundryBluetoothTests {
    @MainActor @Test(arguments: [1,5])
    func smartLaundryBluetoothConfirmedStart(module: Int) async throws {
        let service = radioService(), link = FakeWasher(), token = try SmartLaundryCredential(token: "mock\(module)")
        let washer = try await service.scanWasher(qrCode: "https://\(DeviceHosts.washerLink)/u_download.html?type=\(DeviceHosts.washerType)&uuid=mock", credential: token)
        let order = try await service.startBluetoothWasher(washer, orderID: "7", credential: token, link: link)
        #expect(link.closed && order.status == 40)
        #expect(link.writes == (module == 1 ? [.order, .mode] : [.outgoing, .acknowledge, .outgoing]))
    }
    @MainActor @Test func smartLaundryBluetoothRejectsUnpaidAndEmptyCommand() async throws {
        let service = radioService(), token = try SmartLaundryCredential(token: "reject")
        let washer = try await service.scanWasher(qrCode: "https://\(DeviceHosts.washerLink)/u_download.html?type=\(DeviceHosts.washerType)&uuid=mock", credential: token)
        for id in ["8","7"] {
            let link = FakeWasher()
            do {
                _ = try await service.startBluetoothWasher(washer, orderID: id, credential: token, link: link)
                Issue.record("Unexpected start")
            } catch let error as SmartLaundryBluetoothError {
                #expect(error == (id == "8" ? .notReady : .rejected))
            }
            #expect(link.closed && link.writes.isEmpty)
            #expect(link.connected == (id == "7"))
        }
    }
}
private final class RadioProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let json: String
        switch url.path {
        case "/api/v1/devices/scanWasherCode":
            let module = auth == "Bearer mock5" ? 5 : 1
            json = #"{"code":0,"data":{"result":{"deviceId":"A","moduleType":\#(module),"macAddress":"010203040506"}}}"#
        case "/api/v1/app/washer/devices/program/info":
            json = #"{"code":0,"data":{"deviceId":"A","deviceTypeId":1,"storeId":"B","storeName":"示例","deviceNo":"02","deviceWashModel":[]}}"#
        case "/api/v1/orders/8/detail":
            json = #"{"code":0,"data":{"orderId":8,"deviceId":"A","payFlag":0,"status":20}}"#
        case "/api/v1/orders/7/detail":
            let status = url.query == nil ? 40 : 20
            json = #"{"code":0,"data":{"orderId":7,"deviceId":"A","payFlag":1,"status":\#(status)}}"#
        case "/api/v1/ble/data/report/nordic":
            json = auth == "Bearer reject" ? #"{"code":0,"data":{}}"# : #"{"errorCode":0,"orderNo":"0102","command":"AE"}"#
        case "/api/v1/ble/data/report": json = #"{"code":0}"#
        case "/api/v1/ble/command/acquire": json = #"[{"packages":["ABCD"]}]"#
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
