import Foundation
import Testing
@testable import WUSTFoundation

struct CampusCardTests {
    @Test func standardCipherVectors() throws {
        let digest = CardSM2.decodeHex("66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0")
        #expect(CardSM3.hash(Array("abc".utf8)) == digest)
        let key = try #require(CardSM2.decodeHex("0123456789abcdeffedcba9876543210"))
        let block = try #require(CardSM2.decodeHex("681edf34d206965e86b3e94f536e4246"))
        #expect(CardSM4.decrypt(block, keys: CardSM4.decryptionKeys(key)) == key)
        var invalid = [UInt8](repeating: 0, count: 65)
        invalid[0] = 4
        #expect(throws: CampusCardError.invalidResponse) {
            try CardSM2.encrypt([1], publicKey: invalid)
        }
    }

    private var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CardProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func nativeLoginAndBoundMeter() async throws {
        let challenge = try await CampusCardLogin.challenge(session: session)
        let client = try await challenge.login(account: "student", password: "test-only", captcha: "1234")
        #expect(try await client.cardBalance() == 0)
        let meter = try await client.electricity()
        #expect(meter.address == "宿舍一楼")
        #expect(meter.cardBalance == 12)
        #expect(meter.quantity == Decimal(string: "62.07"))
        #expect(meter.balance == nil)
        #expect(meter.estimatedBalance == Decimal(string: "35.38"))
    }

    @Test func reuseAndRotateSession() async throws {
        let challenge = try await CampusCardLogin.challenge(session: session)
        let client = try await challenge.login(account: "student", password: "test-only", captcha: "1234")
        let saved = try JSONEncoder().encode(client.snapshot)
        let restored = try JSONDecoder().decode(CampusCardSessionSnapshot.self, from: saved)
        let resumed = CampusCardClient(snapshot: restored, session: session)
        #expect(try await resumed.cardBalance() == 0)
        let rotated = try await resumed.renewed()
        #expect(try await rotated.cardBalance() == 16)
        await #expect(throws: CampusCardError.loginRequired) { try await rotated.renewed() }
        await #expect(throws: CampusCardError.loginRequired) {
            try await CampusCardClient(token: "expired", session: session).renewed()
        }
        let bad = Data(#"{"accessToken":"bad\nheader"}"#.utf8)
        #expect(throws: CampusCardError.invalidResponse) {
            try JSONDecoder().decode(CampusCardSessionSnapshot.self, from: bad)
        }
    }

    @Test func preservesRealZeroAndRejectsInvalidReadings() async throws {
        let meter = try await CampusCardClient(token: "zero", session: session).electricity()
        #expect(meter.balance == 0 && meter.estimatedBalance == nil && meter.cardBalance == 15)
        let invalid = CampusCardClient(token: "invalid", session: session)
        await #expect(throws: CampusCardError.missingBalance) { try await invalid.cardBalance() }
        await #expect(throws: CampusCardError.missingReading) { try await invalid.electricity() }
    }

    @Test func selectMeterWithoutBindingAndChangeParent() async throws {
        let client = CampusCardClient(token: "unbound", session: session)
        let areas = try await client.electricityLocations()
        #expect(areas.map(\.kind) == [.area, .area])
        for area in areas {
            let levels = try await client.electricityLocations(under: area)
            let level = try #require(levels.first)
            #expect(level.kind == .level && !level.isMeter)
            let rooms = try await client.electricityLocations(under: level)
            let room = try #require(rooms.first)
            #expect(room.isMeter && room.address == area.name + "照明一层001")
            let reading = try await client.electricity(at: room)
            #expect(reading.address == room.address)
            #expect(reading.quantity == (area.name == "东区" ? 1 : 2))
            await #expect(throws: CampusCardError.invalidSelection) {
                try await client.electricityLocations(under: room)
            }
        }
        await #expect(throws: CampusCardError.missingRoom) { try await client.electricity() }
    }

    @Test func defaultPathMatchesPickerWithoutRebinding() async throws {
        let client = CampusCardClient(token: "path", session: session)
        let path = try await client.defaultElectricityPath()
        #expect(path.map(\.kind) == [.area, .level, .room])
        #expect(path.map(\.isMeter) == [false, false, true])
        #expect(path.last?.address == "东区照明一层001室")
        let levels = try await client.electricityLocations(under: path.first)
        let rooms = try await client.electricityLocations(under: levels.first)
        #expect(path.last == rooms.first)
        #expect(Set(path + rooms).count == 3)
        let unbound = CampusCardClient(token: "unbound", session: session)
        #expect(try await unbound.defaultElectricityPath().isEmpty)
        let expired = CampusCardClient(token: "expired", session: session)
        await #expect(throws: CampusCardError.loginRequired) { try await expired.defaultElectricityPath() }
    }

    @Test func restoreMeterBookmarkWithoutBinding() async throws {
        let original = CampusCardClient(token: "path", session: session)
        let path = try await original.defaultElectricityPath()
        #expect(path.first?.bookmark == nil)
        let bookmark = try #require(path.last?.bookmark)
        let saved = try JSONEncoder().encode(bookmark)
        let decoded = try JSONDecoder().decode(CampusElectricityLocation.Bookmark.self, from: saved)
        let next = CampusCardClient(token: "unbound", session: session)
        let restored = try await next.electricityPath(for: decoded)
        let meter = try #require(restored.last)
        #expect(meter != path.last)
        #expect(meter.name == "001")
        #expect(try await next.electricity(at: meter).quantity == 1)
        let unknown = try JSONDecoder().decode(CampusElectricityLocation.Bookmark.self,
            from: Data(#"{"address":"001","fields":{"area":"1","level":"L","room":"unknown"}}"#.utf8))
        await #expect(throws: CampusCardError.invalidSelection) { try await next.electricityPath(for: unknown) }
    }

    @Test func bindElectricityVerifiesSchoolDefault() async throws {
        let client = CampusCardClient(token: "bind", session: session)
        let areas = try await client.electricityLocations()
        let area = try #require(areas.first)
        await #expect(throws: CampusCardError.invalidSelection) { try await client.bindElectricity(at: area) }
        let levels = try await client.electricityLocations(under: area)
        let rooms = try await client.electricityLocations(under: levels.first)
        let room = try #require(rooms.first)
        let other = CampusCardClient(token: "another", session: session)
        await #expect(throws: CampusCardError.invalidSelection) { try await other.bindElectricity(at: room) }
        try await client.bindElectricity(at: room)
    }

    @Test func bindingRefusalAndUnconfirmedWrite() async throws {
        for (token, expected) in [("denyBind", CampusCardError.rejected), ("wrongDefault", .bindingUnconfirmed),
                                  ("expiredAfterBind", .bindingUnconfirmed)] {
            let client = CampusCardClient(token: token, session: session)
            let areas = try await client.electricityLocations()
            let levels = try await client.electricityLocations(under: areas.first)
            let rooms = try await client.electricityLocations(under: levels.first)
            let room = try #require(rooms.first)
            await #expect(throws: expected) { try await client.bindElectricity(at: room) }
        }
    }

    @Test func rejectPartialStaleAndCyclicSelections() async throws {
        let client = CampusCardClient(token: "unbound", session: session)
        let areas = try await client.electricityLocations()
        let area = try #require(areas.first)
        await #expect(throws: CampusCardError.invalidSelection) { try await client.electricity(at: area) }
        let other = CampusCardClient(token: "another", session: session)
        await #expect(throws: CampusCardError.invalidSelection) { try await other.electricityLocations(under: area) }
        let cyclic = CampusCardClient(token: "cycle", session: session)
        await #expect(throws: CampusCardError.invalidResponse) { try await cyclic.electricityLocations() }
    }

    @Test func expiredSessionAndUnboundRoom() async {
        let expired = CampusCardClient(token: "expired", session: session)
        await #expect(throws: CampusCardError.loginRequired) { try await expired.cardBalance() }
        let unbound = CampusCardClient(token: "unbound", session: session)
        await #expect(throws: CampusCardError.missingRoom) { try await unbound.electricity() }
    }
}

private final class CardProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let token = request.value(forHTTPHeaderField: "Authorization")
        #expect(url.host == "ykt.wust.edu.cn" && url.scheme == "https")
        #expect(request.value(forHTTPHeaderField: "V8-Language") == "zh-CN")
        func reply(_ data: Data, status: Int = 200) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if token == "expired" { return reply(Data(), status: 401) }
        if url.path == "/server/home/imgCode" {
            #expect(request.httpMethod == "GET" && token == nil)
            #expect(url.query?.hasPrefix("id=") == true)
            return reply(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!)
        }
        #expect(request.httpMethod == "POST")
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { body = Data(buffer.prefix(count)) }
        }
        let result: String
        switch url.path {
        case "/server/auth/getEncrypt":
            #expect(String(decoding: body, as: UTF8.self) == #"{"pc":true}"#)
            // Synthetic wrapped public key, generated offline.
            result = #"{"id":"fixture","publicKey":"7fabUR3XkV9VeiqhO41gbINUBejstc1SgyUM51dh3iuPp1MPfaNnZUQh+/ebVC22UoM2rhMvZ/9sCNy4oWzzSz56RdiXMcw4YaT8XaZWdHwvWwQUOnmI8GGj6xOhrL1hvCWEBbBvBkNPUCVvRXPc69xN+3Jhi68HH2YvX8fjhz2PCjz2MYBLHYvmp1WcLPR2"}"#
        case "/server/auth/host/pcauth":
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            #expect(fields?.count == 2 && fields?["id"] == "fixture")
            #expect(fields?["params"]?.allSatisfy(\.isHexDigit) == true)
            #expect(token == nil)
            result = #"{"accessToken":"valid","refreshToken":"first"}"#
        case "/server/auth/updateToken":
            #expect(token == nil)
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            if fields == ["refreshToken":"second"] {
                return reply(Data(#"{"success":false,"message":"token过期"}"#.utf8))
            }
            #expect(fields == ["refreshToken":"first"])
            result = #"{"accessToken":"rotated","refreshToken":"second"}"#
        case "/server/user/info":
            if token == "rotated" { result = #"{"user":{"balance":16}}"#; break }
            #expect(token == "valid" || token == "invalid")
            result = token == "invalid" ? #"{"user":{"balance":"12***"}}"# : #"{"user":{"balance":"0.00"}}"#
        case "/server/utilities/typeList":
            result = #"[{"utilityType":"electric","enable":true}]"#
        case "/server/utilities/bind":
            #expect(["bind", "denyBind", "wrongDefault", "expiredAfterBind"].contains(token ?? ""))
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            #expect(fields == ["utilityType":"electric", "appId":"electric",
                               "bigArea":"", "bigAreaName":"", "area":"1", "areaName":"东区",
                               "building":"", "buildingName":"", "unit":"", "unitName":"",
                               "level":"L", "levelName":"照明一层", "room":"001", "roomName":"001",
                               "subArea":"", "subAreaName":""])
            if token == "denyBind" { return reply(Data(#"{"success":false}"#.utf8)) }
            if token == "bind" { return reply(Data(#"{"success":true}"#.utf8)) }
            result = "null"
        case "/server/utilities/config":
            if token == "path" {
                result = #"{"location":{"area":1,"areaName":"东区","level":"L","levelName":"照明一层","room":"001","roomName":"001室"}}"#
                break
            }
            if token == "expiredAfterBind" { return reply(Data(), status: 401) }
            if token == "bind" {
                result = #"{"location":{"area":"1","level":"L","room":"001","unit":null}}"#
                break
            }
            #expect(token != "denyBind")
            result = token == "unbound" ? "{}" : #"{"location":{"room":"001","area":2,"unit":"","buildingName":"宿舍","levelName":"一楼"}}"#
        case "/server/utilities/location":
            let fields = (try? JSONDecoder().decode([String:String].self, from: body)) ?? [:]
            #expect(fields.count == 10 && fields["utilityType"] == "electric" && fields["appId"] == "electric")
            #expect(fields["bigArea"] == "" && fields["building"] == "" && fields["unit"] == "")
            #expect(fields["room"] == "" && fields["subArea"] == "")
            switch fields["locationType"] {
            case "bigArea":
                #expect(fields["area"] == "" && fields["level"] == "")
                let next = token == "cycle" ? "area" : "unit"
                result = #"{"locationType":"area","nextLocationType":"\#(next)","end":false,"locationList":[{"id":1,"name":"东区"},{"id":2,"name":"西区"}]}"#
            case "unit", "level":
                #expect(fields["level"] == "")
                result = #"{"locationType":"level","nextLocationType":"room","end":false,"locationList":[{"id":"L","name":"照明一层"}]}"#
            case "room":
                #expect(fields["level"] == "L")
                result = #"{"locationType":"room","end":true,"nextLocationType":null,"locationList":[{"id":"001","name":"001"}]}"#
            default: return reply(Data(), status: 400)
            }
        case "/server/utilities/account":
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            if token == "unbound" {
                let area = fields?["area"] ?? ""
                #expect(["1", "2"].contains(area))
                #expect(fields == ["appId":"electric","utilityType":"electric","area":area,"bigArea":"","room":"001","building":"","level":"L","unit":"","subArea":""])
                result = #"{"templateList":[{"code":"quantity","value":"\#(area)","unit":"度"}]}"#
                break
            }
            #expect(fields == ["appId":"electric","utilityType":"electric","area":"2","bigArea":"","room":"001","building":"","level":"","unit":"","subArea":""])
            switch token {
            case "invalid": result = #"{"balance":15,"templateList":[{"code":"quantity","value":5,"unit":"元"}]}"#
            case "zero": result = #"{"templateList":[{"code":"balance","value":0,"unit":"元"},{"code":"ykt_balance","value":15,"unit":"元"}]}"#
            default: result = #"{"balance":"12.00","templateList":[{"code":"quantity","value":"62.07","unit":"度"},{"code":"price","value":0.57,"unit":"元/度"},{"code":"balance","value":null,"unit":"元"}]}"#
            }
        default: return reply(Data(), status: 404)
        }
        reply(Data("{\"success\":true,\"resultData\":\(result)}".utf8))
    }
}
