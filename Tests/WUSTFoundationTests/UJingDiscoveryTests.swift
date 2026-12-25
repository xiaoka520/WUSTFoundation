import Foundation
import Testing
import WUSTFoundation

private func ujingService() -> UJingDiscovery {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [UJingProtocol.self]
    return UJingDiscovery(session: URLSession(configuration: configuration))
}

@Test func ujingDiscoveryByCampusAndStore() async throws {
    let service = ujingService()
    try await service.sendSMSCode(to: "10000000000")
    let credential = try await service.login(mobile: "10000000000", code: "123456")
    let stores = try await service.fetchNearbyStores(credential: credential)
    #expect(stores.map(\.id) == ["42"])
    let store = try #require(stores.first)
    #expect(store.distanceMeters == 123.5)
    #expect(store.idleWashers == 3)
    #expect(store.totalWashers == 7)
    let groups = try await service.fetchMachineGroups(storeID: store.id, credential: credential)
    #expect(groups.map(\.name) == ["波轮", "滚筒"])
    #expect(groups.map(\.idle) == [3, 0])
    #expect(groups.map(\.waitMinutes) == [nil, 15])
}

@Test func ujingCustomLocationAndEmptyPage() async throws {
    let stores = try await ujingService().fetchNearbyStores(
        credential: UJingCredential(token: "demo"), latitude: 31, longitude: 115,
        radiusMeters: 1000, page: 2, keyword: " 南区 & 北区 ")
    #expect(stores.isEmpty)
}

@Test func ujingInvalidInputsAndFailures() async throws {
    let service = ujingService()
    let credential = try UJingCredential(token: "demo")
    #expect(throws: UJingError.invalidInput) { try UJingCredential(token: "a\r\nb") }
    await #expect(throws: UJingError.invalidInput) {
        try await service.fetchNearbyStores(credential: credential, latitude: .nan)
    }
    await #expect(throws: UJingError.loginRequired) {
        try await service.fetchNearbyStores(credential: UJingCredential(token: "expired"))
    }
    await #expect(throws: UJingError.invalidResponse) {
        try await service.fetchMachineGroups(storeID: "bad", credential: credential)
    }
}

@Test func ujingIncompleteReserveUsesStoreTagsWithoutInventingCounts() async throws {
    let groups = try await ujingService().fetchMachineGroups(
        storeID: "room-01", credential: UJingCredential(token: "demo"))
    #expect(groups.map(\.name) == ["波轮", "滚筒"])
    #expect(groups.map(\.idle) == [1, 1])
    #expect(groups.map(\.total) == [1, 1])
    #expect(groups.allSatisfy { $0.waitMinutes == nil })
}

@Test func ujingReserveRejectionsAreNotRetriedAsStoreInfo() async throws {
    let service = ujingService()
    let credential = try UJingCredential(token: "demo")
    await #expect(throws: UJingError.loginRequired) {
        try await service.fetchMachineGroups(storeID: "expired", credential: credential)
    }
    await #expect(throws: UJingError.rejected(1603)) {
        try await service.fetchMachineGroups(storeID: "rejected", credential: credential)
    }
}

private final class UJingProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        let auth = request.value(forHTTPHeaderField: "Authorization")
        #expect(url.host == "phoenix.ujing.online")
        let json: String
        switch url.path {
        case "/api/v1/captcha":
            #expect(auth == nil)
            #expect(query == ["mobile": "10000000000", "type": "1"])
            json = #"{"code":0}"#
        case "/api/v1/login":
            #expect(request.httpMethod == "POST")
            json = #"{"code":0,"data":{"token":"demo","isTempToken":false}}"#
        case "/api/v1/stores/near" where auth == "Bearer expired":
            json = #"{"code":401}"#
        case "/api/v1/stores/near":
            #expect(auth == "Bearer demo")
            #expect(query["mode"] == "BA")
            if query["page"] == "2" {
                #expect(query["lat"] == "31.0" && query["lont"] == "115.0")
                #expect(query["keyword"] == "南区 & 北区" && query["scope"] == "1000")
                json = #"{"code":200,"data":{"storeList":[]}}"#
            } else {
                #expect(query["lat"] == "30.439405" && query["lont"] == "114.268024")
                json = """
                {"code":0,"data":{"storeList":[
                  {"id":42,"name":"南区","distance":"123.5","storeInfo":[
                    {"category":"1","access":3,"num":"4"},{"category":1,"access":"0","num":3},
                    {"category":2,"access":10,"num":10}]},
                  {"id":"42","name":"南区","storeInfo":[{"category":1,"access":1,"num":1}]},
                  {"id":"43","name":"烘干","storeInfo":[{"category":2,"access":1,"num":1}]}
                ]}}
                """
            }
        case "/api/v1/app/washer/store/info":
            #expect(auth == "Bearer demo")
            #expect(request.httpMethod == "GET")
            if query["storeId"] == "bad" {
                json = #"{"code":0,"data":{"deviceTags":[{"idleNum":4,"totalNum":3}]}}"#
            } else {
                #expect(query == ["storeId": "room-01"])
                json = """
                {"code":0,"data":{"deviceTags":[
                  {"deviceTypeName":"波轮","idleNum":"1","totalNum":1},
                  {"deviceTypeName":"滚筒","idleNum":1,"totalNum":"1"}
                ]}}
                """
            }
        case "/api/v1/devices/reserve":
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "x-app-code") == "ZA")
            #expect(auth == "Bearer demo")
            if query["storeId"] == "expired" {
                json = #"{"code":401}"#
            } else if query["storeId"] == "rejected" {
                json = #"{"code":1603}"#
            } else if query["storeId"] == "room-01" {
                json = """
                {"code":0,"data":{"devices":[
                  {"device":{"deviceTypeName":"波轮","free":1,"total":1}},
                  {"device":{"deviceTypeName":"滚筒","free":null,"total":1,"waitTime":5}}
                ]}}
                """
            } else if query["storeId"] == "bad" {
                json = #"{"code":0,"data":{"devices":[{"device":{"free":4,"total":3}}]}}"#
            } else {
                #expect(query["storeId"] == "42")
                json = """
                {"code":0,"data":{"devices":[
                  {"device":{"deviceTypeName":"波轮","free":"3","total":4,"waitTime":0}},
                  {"device":{"deviceTypeName":"滚筒","free":0,"total":3,"waitTime":"15"}}
                ]}}
                """
            }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
