import Foundation
import Testing
@testable import WUSTFoundation
private func smartLaundryService() -> SmartLaundryDiscovery {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SmartLaundryProtocol.self]
    return SmartLaundryDiscovery(session: URLSession(configuration: configuration))
}
@Test func smartLaundryDiscoveryByCampusAndStore() async throws {
    let loginService = smartLaundryService()
    try await loginService.sendSMSCode(to: "10000000000")
    let original = try await loginService.login(mobile: "10000000000", code: "123456")
    let bytes = try JSONEncoder().encode(original)
    let credential = try JSONDecoder().decode(SmartLaundryCredential.self, from: bytes)
    let service = smartLaundryService()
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
@Test func smartLaundryCredentialValidatesDecodedSecretsAndRedactsOutput() throws {
    let decoder = JSONDecoder()
    let credential = try decoder.decode(SmartLaundryCredential.self, from: Data(#"{"token":"fake-secret"}"#.utf8))
    #expect(String(describing: credential) == "SmartLaundryCredential(<redacted>)")
    #expect(String(reflecting: credential) == "SmartLaundryCredential(<redacted>)")
    for token in ["", "invalid token", "a\r\nb", "非 ASCII"] {
        let bytes = try JSONEncoder().encode(["token": token])
        #expect(throws: SmartLaundryError.invalidInput) { try decoder.decode(SmartLaundryCredential.self, from: bytes) }
    }
    #expect(throws: DecodingError.self) {
        try decoder.decode(SmartLaundryCredential.self, from: Data(#"{"token":"demo","mobileID":"bad"}"#.utf8))
    }
}
@Test func smartLaundryCustomLocationAndEmptyPage() async throws {
    let stores = try await smartLaundryService().fetchNearbyStores(
        credential: SmartLaundryCredential(token: "demo"), latitude: 31, longitude: 115,
        radiusMeters: 1000, page: 2, keyword: " 南区 & 北区 ")
    #expect(stores.isEmpty)
}
@Test func smartLaundryInvalidInputsAndFailures() async throws {
    let service = smartLaundryService()
    let credential = try SmartLaundryCredential(token: "demo")
    #expect(throws: SmartLaundryError.invalidInput) { try SmartLaundryCredential(token: "a\r\nb") }
    await #expect {
        try await service.fetchNearbyStores(credential: credential, latitude: .nan)
    } throws: { ($0 as? WUSTFailure)?.code == .input }
    await #expect {
        try await service.fetchNearbyStores(credential: SmartLaundryCredential(token: "expired"))
    } throws: { ($0 as? WUSTFailure)?.code == .expired }
    await #expect {
        try await service.fetchMachineGroups(storeID: "bad", credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
}
@Test func smartLaundryIncompleteReserveUsesStoreTagsWithoutInventingCounts() async throws {
    let groups = try await smartLaundryService().fetchMachineGroups(
        storeID: "room-01", credential: SmartLaundryCredential(token: "demo"))
    #expect(groups.map(\.name) == ["波轮", "滚筒"])
    #expect(groups.map(\.idle) == [1, 1])
    #expect(groups.map(\.total) == [1, 1])
    #expect(groups.allSatisfy { $0.waitMinutes == nil })
}
@Test func smartLaundryReserveRejectionsAreNotRetriedAsStoreInfo() async throws {
    let service = smartLaundryService()
    let credential = try SmartLaundryCredential(token: "demo")
    await #expect {
        try await service.fetchMachineGroups(storeID: "expired", credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .expired }
    await #expect {
        try await service.fetchMachineGroups(storeID: "rejected", credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .denied }
}
@Test func smartLaundryNearbyCategoriesRemainAvailableWhenDetailsAreRejected() async throws {
    let service = smartLaundryService()
    let credential = try SmartLaundryCredential(token: "demo")
    let stores = try await service.fetchNearbyStores(credential: credential, keyword: "categories")
    let store = try #require(stores.first)
    #expect(store.idleWashers == 1 && store.totalWashers == 2)
    #expect(store.storeInfo.map(\.category) == [1, 1, 2])
    #expect(store.storeInfo.map(\.name) == ["波轮", nil, "烘干"])
    #expect(store.storeInfo.map(\.idle) == [1, 0, 3])
    #expect(store.storeInfo.map(\.total) == [1, 1, 4])
    #expect(store.storeInfo.map(\.waitTime) == [nil, nil, 12])
    await #expect {
        try await service.fetchStoreMachineGroups(storeID: store.id, credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .denied }
    await #expect {
        try await service.fetchMachineGroups(storeID: store.id, credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .denied }
}
@Test func smartLaundryStoreStatisticsAndReserve1614StayIndependent() async throws {
    let service = smartLaundryService()
    let credential = try SmartLaundryCredential(token: "demo")
    await #expect {
        try await service.fetchMachineGroups(storeID: "stats", credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .denied }
    let groups = try await service.fetchStoreMachineGroups(storeID: "stats", credential: credential)
    #expect(groups.map(\.idle) == [1])
    #expect(groups.map(\.total) == [2])
    #expect(groups.first?.waitMinutes == nil)
    await #expect {
        try await service.fetchStoreMachineGroups(storeID: "denied", credential: credential)
    } throws: { ($0 as? WUSTFailure)?.code == .denied }
}
@Test func smartLaundryStorePageLooksBeyondFilteredAndOverlappingRows() async throws {
    let service = smartLaundryService()
    let credential = try SmartLaundryCredential(token: "demo")
    let first = try await service.fetchNearbyStorePage(credential: credential, keyword: "pages")
    #expect(first.rawCount == 3)
    let row = try #require(first.stores.first?.storeInfo.first)
    #expect(row.isWasher && row.name == nil && row.waitTime == nil)
    #expect(row.idle == 1 && row.total == 2)
    #expect(first.stores.map(\.id) == ["a"])
    #expect(first.nextPage == 3)
    let last = try await service.fetchNearbyStorePage(credential: credential, page: 3, keyword: "pages",
                                                      excludingStoreIDs: ["a"])
    #expect(last.stores.map(\.id) == ["b"])
    #expect(last.continuation == .end)
}
@Test func smartLaundryStorePageAvoidsRepeatsAndPreservesProbeFailure() async throws {
    let service = smartLaundryService()
    let credential = try SmartLaundryCredential(token: "demo")
    let repeated = try await service.fetchNearbyStorePage(credential: credential, keyword: "repeat")
    #expect(repeated.nextPage == nil)
    #expect(repeated.continuation == .unknown)
    let rejected = try await service.fetchNearbyStorePage(credential: credential, keyword: "fail")
    #expect(rejected.stores.map(\.id) == ["a"])
    #expect(rejected.continuation == .failed(.rejected(1614)))
}
@Test func smartLaundryOrdersRefreshRunningSnapshots() async throws {
    let orders = try await smartLaundryService().fetchRunningOrders(credential: SmartLaundryCredential(token: "demo"))
    #expect(orders.map(\.id) == ["9007199254740993", "2"])
    let active = try #require(orders.first)
    #expect(active.deviceNo == "007" && active.deviceID == nil)
    #expect(active.status == 40 && active.remainingSeconds == 125)
    #expect(active.estimatedEndTime == active.observedAt.addingTimeInterval(125))
    #expect(orders.last?.isPaused == true && orders.last?.estimatedEndTime == nil)
}
@Test func smartLaundryOrdersHistoryAndDetailValidation() async throws {
    let service = smartLaundryService()
    let token = try SmartLaundryCredential(token: "demo")
    let history = try await service.fetchHistoryOrders(credential: token, page: 2)
    let item = try #require(history.first)
    #expect(item.deviceNo == "8" && item.deviceID == "sample-id")
    #expect(item.createdAt != nil && item.statusRemark == "订单完成")
    #expect(item.estimatedEndTime == nil)
    await #expect {
        try await service.fetchOrderDetail(orderID: item.id, credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
    await #expect {
        try await service.fetchOrderDetail(orderID: "../history", credential: token)
    } throws: { ($0 as? WUSTFailure)?.code == .input }
    await #expect {
        try await service.fetchRunningOrders(credential: SmartLaundryCredential(token: "expired"))
    } throws: { ($0 as? WUSTFailure)?.code == .expired }
}
@Test func smartOrderNegativeCountdownIsNotAnAbsentField() async throws {
    let service = smartLaundryService()
    let token = try SmartLaundryCredential(token: "demo")
    for id in ["negative", "negativeText"] {
        await #expect { try await service.fetchOrderDetail(orderID: id, credential: token) }
            throws: { error in
                guard let failure = error as? WUSTFailure else { return false }
                return failure.code == .inconsistent && failure.fieldPath == ["data", "remainTime"]
            }
    }
    let absent = try await service.fetchOrderDetail(orderID: "absent", credential: token)
    let zero = try await service.fetchOrderDetail(orderID: "zero", credential: token)
    #expect(absent.remainingSeconds == nil)
    #expect(zero.remainingSeconds == 0)
}

@Test func smartOrderIDSeparatesInvalidFieldsFromWrongOrder() async throws {
    let service = smartLaundryService()
    let token = try SmartLaundryCredential(token: "demo")
    for (id, code) in [("missing", WUSTErrorCode.missing), ("null", .null), ("type", .type), ("format", .format), ("3", .inconsistent)] {
        await #expect { try await service.fetchOrderDetail(orderID: id, credential: token) }
            throws: { error in
                guard let failure = error as? WUSTFailure else { return false }
                return failure.code == code && failure.fieldPath == ["data", "orderId"]
            }
    }
}
private final class SmartLaundryProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        let auth = request.value(forHTTPHeaderField: "Authorization")
        #expect(url.host == DeviceHosts.washerAPI)
        let json: String
        if url.path.hasPrefix("/api/v1/orders/") {
            #expect(request.httpMethod == "GET")
            #expect(auth == "Bearer demo" || auth == "Bearer expired")
        }
        switch url.path {
        case "/api/v1/orders/running" where auth == "Bearer expired":
            json = #"{"code":401}"#
        case "/api/v1/orders/running":
            json = #"{"code":0,"data":[{"orderId":9007199254740993,"deviceNo":"007"},{"orderId":"2"}]}"#
        case "/api/v1/orders/9007199254740993/detail":
            json = #"{"code":0,"data":{"orderId":"9007199254740993","status":"40","remainTime":"125","isPauseStatus":0}}"#
        case "/api/v1/orders/2/detail":
            json = #"{"code":0,"data":{"orderId":2,"status":30,"remainTime":12,"isPauseStatus":true}}"#
        case "/api/v1/orders/history":
            #expect(query == ["page":"2","size":"10"])
            json = """
            {"code":0,"data":[{"orderId":3,"deviceNo":8,"deviceId":"sample-id","status":50,
             "statusRemark":"订单完成","remainTime":50,"createAt":"2026-09-22T10:05:51Z"}]}
            """
        case let path where path.hasPrefix("/api/v1/orders/") && path.hasSuffix("/detail"):
            guard let body = LaundrySamples.orderDetails[url.deletingLastPathComponent().lastPathComponent] else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            json = body
        case "/api/v1/captcha":
            #expect(auth == nil)
            #expect(query == ["mobile": "10000000000", "type": "1"])
            json = #"{"code":0}"#
        case "/api/v1/login":
            #expect(request.httpMethod == "POST")
            let mobileID = request.value(forHTTPHeaderField: "x-mobile-id") ?? ""
            #expect(UUID(uuidString: mobileID) != nil)
            json = #"{"code":0,"data":{"token":"\#(mobileID)","isTempToken":false}}"#
        case "/api/v1/stores/near" where auth == "Bearer expired":
            json = #"{"code":401}"#
        case "/api/v1/stores/near" where query["keyword"] == "categories":
            #expect(auth == "Bearer demo")
            json = """
            {"code":0,"data":{"storeList":[{"id":"mixed","name":"示例","storeInfo":[
              {"category":"1","name":" 波轮 ","access":"1","num":1},
              {"category":1,"name":" ","access":0,"num":"1","waitTime":-1},
              {"category":2,"name":"烘干","access":3,"num":4,"waitTime":"12"},
              {"category":3,"name":"其他","num":1}
            ]}]}}
            """
        case "/api/v1/stores/near" where ["pages", "repeat", "fail"].contains(query["keyword"] ?? ""):
            #expect(auth == "Bearer demo")
            #expect(query["size"] == "50")
            let a = #"{"id":"a","name":"A","storeInfo":[{"category":1,"access":1,"num":2}]}"#
            let b = #"{"id":"b","name":"B","storeInfo":[{"category":1,"access":0,"num":2}]}"#
            let dryer = #"{"id":"d","storeInfo":[{"category":2,"access":1,"num":1}]}"#
            switch (query["keyword"], query["page"]) {
            case (_, "1"), ("repeat", "2"):
                json = #"{"code":0,"data":{"storeList":[\#(a),\#(a),\#(dryer)]}}"#
            case ("pages", "2"):
                json = #"{"code":0,"data":{"storeList":[\#(dryer)]}}"#
            case ("pages", "3"):
                json = #"{"code":0,"data":{"storeList":[\#(a),\#(b)]}}"#
            case ("pages", "4"):
                json = #"{"code":0,"data":{"storeList":[]}}"#
            case ("fail", "2"):
                json = #"{"code":1614}"#
            default:
                Issue.record("Unexpected page request")
                json = #"{"code":400}"#
            }
        case "/api/v1/stores/near":
            let mobileID = request.value(forHTTPHeaderField: "x-mobile-id") ?? ""
            #expect(auth == (query["page"] == "2" ? "Bearer demo" : "Bearer " + mobileID))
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
            if query == ["storeId": "mixed"] {
                json = #"{"code":500}"#
            } else if query["storeId"] == "stats" {
                json = #"{"code":0,"data":{"deviceTags":[{"deviceTypeName":"滚筒","idleNum":1,"totalNum":2}]}}"#
            } else if query["storeId"] == "denied" {
                json = #"{"code":1614}"#
            } else if query["storeId"] == "bad" {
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
            let mobileID = request.value(forHTTPHeaderField: "x-mobile-id") ?? ""
            #expect(auth == (query["storeId"] == "42" ? "Bearer " + mobileID : "Bearer demo"))
            if query == ["storeId": "mixed"] || query["storeId"] == "stats" {
                json = #"{"code":1614}"#
            } else if query["storeId"] == "expired" {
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
