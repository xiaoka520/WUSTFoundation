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
        #expect {
            try CardSM2.encrypt([1], publicKey: invalid)
        } throws: { ($0 as? WUSTFailure)?.code == .format }
    }

    private var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CardProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func transactionDateRangeAndPaging() async throws {
        let client = CampusCardClient(token: "trades", session: session)
        let types = try await client.transactionTypes()
        let type = try #require(types.first)
        #expect(type.code == "00" && type.name == "全部")
        let start = try #require(ISO8601DateFormatter().date(from: "2026-01-31T15:59:00Z"))
        let range = start...start.addingTimeInterval(60)
        let result = try await client.transactions(type: type, in: range, page: 2, pageSize: 2)
        #expect(result.page == 2 && result.totalCount == 5 && result.hasMore)
        #expect(result.records.map(\.amount) == [-1.25, 2])
        let last = try await client.transactions(type: type, in: range, page: 3, pageSize: 2)
        #expect(!last.hasMore && last.records.first?.amount == 0)
        await #expect {
            try await client.transactions(type: type, page: 0)
        } throws: { ($0 as? WUSTFailure)?.code == .input }
    }

    @Test func balanceDateRangeAndPaging() async throws {
        let client = CampusCardClient(token: "trades", session: session)
        let filters = try await client.balanceFilters()
        let account = try #require(filters.accounts.first)
        let type = try #require(filters.tradeTypes.first)
        #expect(type.code == "0" && type.name == "全部")
        let start = try #require(ISO8601DateFormatter().date(from: "2026-01-31T15:59:00Z"))
        let range = start...start.addingTimeInterval(60)
        let result = try await client.balanceTransactions(account: account, type: type, in: range, page: 2, pageSize: 2)
        #expect(result.page == 2 && result.totalCount == 5 && result.hasMore)
        #expect(result.records.map(\.amount) == [-1.25, 2])
        let last = try await client.balanceTransactions(account: account, type: type, in: range, page: 3, pageSize: 2)
        #expect(!last.hasMore && last.records.first?.amount == 0)
        await #expect {
            try await client.balanceTransactions(account: account, type: type, page: 0)
        } throws: { ($0 as? WUSTFailure)?.code == .input }
    }

    @Test func balanceTransactionDetails() async throws {
        let client = CampusCardClient(token: "ledger", session: session)
        let filters = try await client.balanceFilters()
        let account = try #require(filters.accounts.first)
        let type = try #require(filters.tradeTypes.first)
        #expect(account.balance == 0 && account.code == "01")
        let result = try await client.balanceTransactions(account: account, type: type)
        #expect(!result.hasMore && result.records.map(\.amount) == [-3, 5, -2])
        let row = try #require(result.records.first)
        #expect(row.transactionID == "00123" && row.isDelayed == true && row.balance == 12.25)
        #expect(row.summary == "消费" && row.createdAt == "2026-02-01 10:00:00")
    }

    @Test func transactionEmptyAndMalformedResponses() async throws {
        let client = CampusCardClient(token: "empty-trades", session: session)
        let filters = try await client.balanceFilters()
        let account = try #require(filters.accounts.first)
        let type = try #require(filters.tradeTypes.first)
        let empty = try await client.balanceTransactions(account: account, type: type)
        #expect(empty.records.isEmpty && !empty.hasMore)
        await #expect {
            try await client.balanceTransactions(account: account, type: type, page: 2)
        } throws: { ($0 as? WUSTFailure)?.code == .format }
    }

    @Test func lostCardNoticesUseCurrentAccount() async throws {
        let client = CampusCardClient(token: "finder", session: session)
        let notices = try await client.lostCardNotices()
        let first = try #require(notices.first)
        #expect(first.publishTime == "2026-12-27" && first.address == "服务台")
        #expect(first.contactName == "联系人" && first.phone == "01234567890")
        let empty = CampusCardClient(token: "empty", session: session)
        #expect(try await empty.lostCardNotices().isEmpty)
        let missingID = CampusCardClient(token: "invalid", session: session)
        await #expect { try await missingID.lostCardNotices() } throws: { ($0 as? WUSTFailure)?.code == .missing }
    }

    @Test func pickupRecordsAndRegistration() async throws {
        let client = CampusCardClient(token: "finder", session: session)
        try await client.registerFoundCard(ownerName: " 失主 ", ownerID: "00123", address: "服务台", phone: "01234567890")
        let records = try await client.pickupRecords()
        let first = try #require(records.first)
        #expect(first.ownerName == "失主" && first.ownerID == "00123" && first.publishTime == "2026-12-27")
        #expect(try await CampusCardClient(token: "empty", session: session).pickupRecords().isEmpty)
        await #expect {
            try await CampusCardClient(token: "expired", session: session).pickupRecords()
        } throws: { ($0 as? WUSTFailure)?.code == .accessExpired }
    }

    @Test func pickupEmptyHistoryIsNotAServiceFailure() async throws {
        #expect(try await CampusCardClient(token: "no-history", session: session).pickupRecords().isEmpty)
        await #expect {
            try await CampusCardClient(token: "unavailable", session: session).pickupRecords()
        } throws: { ($0 as? WUSTFailure)?.code == .rejected }
        await #expect {
            try await CampusCardClient(token: "unauthorized", session: session).pickupRecords()
        } throws: { ($0 as? WUSTFailure)?.code == .accessExpired }
    }

    @Test func pickupListRequiresExplicitHistory() async throws {
        for (token, expected) in [("absent-list", WUSTErrorCode.missing), ("wrong-list", .type)] {
            await #expect {
                try await CampusCardClient(token: token, session: session).pickupRecords()
            } throws: { error in
                guard let failure = error as? WUSTFailure else { return false }
                return failure.code == expected && failure.fieldPath == ["resultData"]
            }
        }
    }

    @Test func pickupValidationAndRejection() async throws {
        let client = CampusCardClient(token: "reject-pickup", session: session)
        for phone in ["  ", "012345678901"] {
            await #expect {
                try await client.registerFoundCard(ownerName: "失主", ownerID: "00123", address: "服务台", phone: phone)
            } throws: { ($0 as? WUSTFailure)?.code == .input }
        }
        await #expect {
            try await client.registerFoundCard(ownerName: "失主", ownerID: "00123", address: "服务台", phone: "01234567890")
        } throws: { ($0 as? WUSTFailure)?.code == .rejected }
    }

    @Test func paymentSettingsVisibilityAndAmounts() async throws {
        let settings = try await CampusCardClient(token: "settings", session: session).paymentSettings()
        let client = CampusCardClient(token: "settings", session: session)
        #expect(try await client.facePayEnabled() == settings.facePayEnabled)
        #expect(try await client.paymentLimits(for: .physical) == settings.physicalCard)
        #expect(try await client.paymentLimits(for: .virtual) == settings.virtualCard)
        #expect(settings.facePayEnabled == false)
        #expect(settings.physicalCard == CampusCardPaymentLimits(perTransaction: 0, daily: 200))
        #expect(settings.virtualCard == CampusCardPaymentLimits(perTransaction: 12.25, daily: 80))
        let hidden = try await CampusCardClient(token: "hidden", session: session).paymentSettings()
        #expect(hidden.facePayEnabled == nil && hidden.physicalCard == nil && hidden.virtualCard == nil)
    }

    @Test func paymentLimitsByCard() async throws {
        let physical = CampusCardClient(token: "physical", session: session)
        try await physical.updatePaymentLimits(for: .physical, perTransaction: 12.25, daily: 50)
        let virtual = CampusCardClient(token: "virtual", session: session)
        try await virtual.updatePaymentLimits(for: .virtual, perTransaction: 0, daily: 80)
        await #expect {
            try await virtual.updatePaymentLimits(for: .virtual, perTransaction: 1, daily: 1.125)
        } throws: { ($0 as? WUSTFailure)?.code == .input }
    }

    @Test func paymentFaceVerification() async throws {
        let rejected = CampusCardClient(token: "deny", session: session)
        await #expect {
            try await rejected.enableFacePay(password: "123456")
        } throws: { ($0 as? WUSTFailure)?.code == .cardPassword }
        let client = CampusCardClient(token: "enable", session: session)
        for password in ["", "12345", "1234567", "a12345", "１２３４５６", "١٢٣٤٥٦"] {
            await #expect {
                try await client.enableFacePay(password: password)
            } throws: { ($0 as? WUSTFailure)?.code == .input }
        }
        try await client.enableFacePay(password: "012345")
        try await CampusCardClient(token: "disable", session: session).disableFacePay()
    }

    @Test func campusCardPasswordFormat() async throws {
        #expect(CampusCardLogin.passwordInput("0A1！２٣23456") == "012345")
        #expect(CampusCardLogin.isValidPassword("000001"))
        let challenge = try await CampusCardLogin.challenge(session: session)
        for password in ["", "12345", "1234567", "A12345", "１２３４５６", "١٢٣٤٥٦"] {
            await #expect {
                _ = try await challenge.login(account: "student", password: password, captcha: "1234")
            } throws: { ($0 as? WUSTFailure)?.code == .input }
        }
    }

    @Test func nativeLoginAndBoundMeter() async throws {
        let challenge = try await CampusCardLogin.challenge(session: session)
        let client = try await challenge.login(account: "student", password: "012345", captcha: "1234")
        #expect(try await client.fetchCardBalance().exactFen == 0)
        let meter = try await client.electricity()
        #expect(meter.address == "宿舍一楼")
        #expect(meter.cardBalance == 12)
        #expect(meter.quantity == Decimal(string: "62.07"))
        #expect(meter.balance == nil)
        #expect(meter.estimatedBalance == Decimal(string: "35.38"))
    }

    @Test func reuseAndRotateSession() async throws {
        let challenge = try await CampusCardLogin.challenge(session: session)
        let client = try await challenge.login(account: "student", password: "012345", captcha: "1234")
        let saved = try JSONEncoder().encode(client.snapshot)
        let restored = try JSONDecoder().decode(CampusCardSessionSnapshot.self, from: saved)
        let resumed = CampusCardClient(snapshot: restored, session: session)
        #expect(try await resumed.cardBalance() == 0)
        let rotated = try await resumed.renewed()
        #expect(try await rotated.cardBalance() == 16)
        await #expect { try await rotated.renewed() } throws: { ($0 as? WUSTFailure)?.code == .refreshRejected }
        await #expect {
            try await CampusCardClient(token: "expired", session: session).renewed()
        } throws: { ($0 as? WUSTFailure)?.code == .noRefresh }
        let bad = Data(#"{"accessToken":"bad\nheader"}"#.utf8)
        #expect {
            try JSONDecoder().decode(CampusCardSessionSnapshot.self, from: bad)
        } throws: { ($0 as? WUSTFailure)?.code == .format }
    }

    @Test func preservesRealZeroAndRejectsInvalidReadings() async throws {
        let meter = try await CampusCardClient(token: "zero", session: session).electricity()
        #expect(meter.balance == 0 && meter.estimatedBalance == nil && meter.cardBalance == 15)
        let invalid = CampusCardClient(token: "invalid", session: session)
        await #expect { try await invalid.cardBalance() } throws: { ($0 as? WUSTFailure)?.code == .format }
        await #expect { try await invalid.electricity() } throws: { ($0 as? WUSTFailure)?.code == .noReading }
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
            await #expect {
                try await client.electricityLocations(under: room)
            } throws: { ($0 as? WUSTFailure)?.code == .input }
        }
        await #expect { try await client.electricity() } throws: { ($0 as? WUSTFailure)?.code == .noRoom }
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
        await #expect { try await expired.defaultElectricityPath() } throws: { ($0 as? WUSTFailure)?.code == .accessExpired }
    }

    @Test func sharedMeterAvailabilityCheck() async throws {
        CardProtocol.checks.withLock { $0 = 0 }
        let client = CampusCardClient(token: "shared-check", session: session)
        let path = try await client.defaultElectricityPath()
        let primary = try #require(path.last)
        let bookmark = try #require(primary.bookmark)
        let restored = try await client.electricityPath(for: bookmark, alongside: primary)
        #expect(restored.last == primary)
        #expect(CardProtocol.checks.withLock { $0 } == 1)
        let other = CampusCardClient(token: "shared-check", session: session)
        await #expect {
            try await other.electricityPath(for: bookmark, alongside: primary)
        } throws: { ($0 as? WUSTFailure)?.code == .input }
        _ = try await other.electricityPath(for: bookmark)
        #expect(CardProtocol.checks.withLock { $0 } == 2)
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
        await #expect { try await next.electricityPath(for: unknown) } throws: { ($0 as? WUSTFailure)?.code == .input }
    }

    @Test func bindElectricityVerifiesSchoolDefault() async throws {
        let client = CampusCardClient(token: "bind", session: session)
        let areas = try await client.electricityLocations()
        let area = try #require(areas.first)
        await #expect { try await client.bindElectricity(at: area) } throws: { ($0 as? WUSTFailure)?.code == .input }
        let levels = try await client.electricityLocations(under: area)
        let rooms = try await client.electricityLocations(under: levels.first)
        let room = try #require(rooms.first)
        let other = CampusCardClient(token: "another", session: session)
        await #expect { try await other.bindElectricity(at: room) } throws: { ($0 as? WUSTFailure)?.code == .input }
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
            await #expect { try await client.bindElectricity(at: room) } throws: {
                ($0 as? WUSTFailure)?.code == (expected == .rejected ? .rejected : .unconfirmed)
            }
        }
    }

    @Test func rejectPartialStaleAndCyclicSelections() async throws {
        let client = CampusCardClient(token: "unbound", session: session)
        let areas = try await client.electricityLocations()
        let area = try #require(areas.first)
        await #expect { try await client.electricity(at: area) } throws: { ($0 as? WUSTFailure)?.code == .input }
        let other = CampusCardClient(token: "another", session: session)
        await #expect { try await other.electricityLocations(under: area) } throws: { ($0 as? WUSTFailure)?.code == .input }
        let cyclic = CampusCardClient(token: "cycle", session: session)
        await #expect { try await cyclic.electricityLocations() } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
    }

    @Test func P0ReliabilityRefresh() async throws {
        let events = TestLocked<[WUSTDiagnosticEvent]>([])
        let warnings = TestLocked<[WUSTFailure]>([])
        let client = CampusCardClient(snapshot: .init(accessToken: "expired", refreshToken: "first"), session: session)
        let reads = CampusCardReadSession(client: client, diagnostics: { event in
            events.withLock { $0.append(event) }
        }, save: { _ in throw URLError(.cannotWriteToFile) }, onPersistenceFailure: { warning in
            warnings.withLock { $0.append(warning) }
        })
        async let first = reads.cardBalance()
        async let second = reads.cardBalance()
        let values = try await [first, second]
        #expect(values == [16, 16])
        let replacement = try await reads.replacement(for: client)
        #expect(try await replacement.cardBalance() == 16)
        let other = CampusCardClient(token: "valid", session: session)
        await #expect(throws: CancellationError.self) { try await reads.replacement(for: other) }
        #expect(try await reads.cardBalance() == 16)
        #expect(events.withLock { $0.filter { $0.operation == .refresh && $0.status == 200 }.count } == 1)
        #expect(warnings.withLock { $0.map(\.code) } == [.saveFailed])
        await reads.close()
        await #expect(throws: CancellationError.self) { try await reads.cardBalance() }
    }

    @Test func P0ReliabilityCloseDuringRefresh() async throws {
        let arrived = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let original = CampusCardClient(snapshot: .init(accessToken: "expired", refreshToken: "first"), session: session)
        let old = CampusCardReadSession(client: original, diagnostics: { event in
            if event.operation == .refresh && event.status == 200 {
                arrived.signal()
                if release.wait(timeout: .now() + 5) == .timedOut { Issue.record("Refresh barrier timed out") }
            }
        }, save: { _ in Issue.record("Saved after logout") }, onPersistenceFailure: { _ in Issue.record("Unexpected save") })
        let request = Task { try await old.cardBalance() }
        let ready = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: arrived.wait(timeout: .now() + 5) == .success)
            }
        }
        await old.close()
        release.signal()
        #expect(ready)
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(await old.snapshot == nil)
        let other = CampusCardReadSession(client: CampusCardClient(token: "valid", session: session),
                                          onPersistenceFailure: { _ in Issue.record("Unexpected save") })
        #expect(try await other.cardBalance() == 0)
    }

    @Test func P0ReliabilityClassification() async throws {
        for (token, expected) in [("maintenance", WUSTErrorCode.maintenance), ("finder", .missing),
                                  ("invalid", .format), ("wrong-type", .type), ("empty-body", .empty)] {
            let client = CampusCardClient(token: token, session: session)
            let reads = CampusCardReadSession(client: client, onPersistenceFailure: { _ in Issue.record("Unexpected save") })
            do {
                _ = try await reads.cardBalance()
                Issue.record("Invalid balance accepted")
            } catch let failure as WUSTFailure {
                #expect(failure.code == expected)
                #expect(failure.recovery != .authenticateService)
                if token == "finder" { #expect(failure.fieldPath == ["resultData", "user", "balance"]) }
            }
        }
    }

    @Test func expiredSessionAndUnboundRoom() async {
        let expired = CampusCardClient(token: "expired", session: session)
        await #expect { try await expired.cardBalance() } throws: { ($0 as? WUSTFailure)?.code == .accessExpired }
        let unbound = CampusCardClient(token: "unbound", session: session)
        await #expect { try await unbound.electricity() } throws: { ($0 as? WUSTFailure)?.code == .noRoom }
    }
}

private final class CardProtocol: URLProtocol, @unchecked Sendable {
    static let checks = TestLocked(0)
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
        if token == "maintenance" { return reply(Data("<html>系统维护中</html>".utf8)) }
        if token == "empty-body" { return reply(Data("  ".utf8)) }
        if token == "wrong-type" { return reply(Data(#"{"success":true,"resultData":{"user":{"balance":true}}}"#.utf8)) }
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
            if token == "finder" || token == "empty" {
                result = #"{"user":{"idSerial":"00042"}}"#
                break
            }
            if token == "settings" {
                result = #"{"user":{"cardStatus":1,"maxAmtCard":"0.00","maxAmtTotalCard":200,"qrcodeStatus":true,"maxAmtQrcode":"12.25","maxAmtTotalQrcode":80}}"#
                break
            }
            if token == "hidden" { result = #"{"user":{"cardStatus":false,"qrcodeStatus":0}}"#; break }
            if token == "rotated" { result = #"{"user":{"balance":16}}"#; break }
            #expect(token == "valid" || token == "invalid")
            result = token == "invalid" ? #"{"user":{"balance":"12***"}}"# : #"{"user":{"balance":"0.00"}}"#
        case "/server/user/tradeListType":
            #expect(token == "trades" || token == "empty-trades")
            result = #"[{"type":"00","name":"全部"}]"#
        case "/server/user/tradeListByPage":
            let fields = try? JSONSerialization.jsonObject(with: body) as? [String:Any]
            let page = fields?["pageNo"] as? Int
            #expect(fields?["accType"] == nil && fields?["tradeType"] as? String == "00")
            if token == "empty-trades" {
                result = page == 0 ? #"{"list":[],"totalCount":0}"# :
                    #"{"list":[{"merchantName":"商户","date":"2026-02-01","amt":"***"}],"totalCount":1}"#
                break
            }
            #expect(token == "trades" && fields?["pageSize"] as? Int == 2)
            #expect(fields?["fromDate"] as? String == "2026-01-31" && fields?["toDate"] as? String == "2026-02-01")
            #expect(page == 1 || page == 2)
            result = page == 1
                ? #"{"list":[{"merchantName":"餐厅","date":"2026-02-01","amt":"-1.25"},{"merchantName":"充值","date":"2026-01-31","amt":2}],"totalCount":"5"}"#
                : #"{"list":[{"merchantName":"商户","date":"2026-01-31","amt":0}],"totalCount":5}"#
        case "/server/user/tradeListConfig":
            #expect(String(decoding: body, as: UTF8.self) == #"{"balance":true}"#)
            result = #"{"accTypes":[{"typeCode":"01","typeName":"账户","balance":"0.00"}],"tradeTypes":[{"type":0,"name":"全部"}]}"#
        case "/server/user/balanceTradeList":
            let fields = try? JSONSerialization.jsonObject(with: body) as? [String:Any]
            let page = fields?["pageNo"] as? Int
            #expect(fields?["accType"] as? String == "01" && fields?["tradeType"] as? Int == 0)
            if token == "ledger" {
                #expect(page == 0 && fields?["pageSize"] as? Int == 10)
                result = #"""
                {"list":[
                    {"merchantName":"餐厅","date":"2026-02-02","amt":"3.00","in":"0","balance":"12.25","delay":1,
                     "journo":"00123","summary":"消费","txDate":"2026-02-01 10:00:00"},
                    {"merchantName":"充值","date":"2026-02-01","amt":"5","in":1,"delay":false},
                    {"merchantName":"餐厅","date":"2026-02-01","amt":"-2","in":0}
                ],"totalCount":3}
                """#
                break
            }
            if token == "empty-trades" {
                result = page == 0 ? #"{"list":[],"totalCount":0}"# :
                    #"{"list":[{"merchantName":"商户","date":"2026-02-01","in":0,"amt":"***"}],"totalCount":1}"#
                break
            }
            #expect(token == "trades" && fields?["pageSize"] as? Int == 2)
            #expect(fields?["fromDate"] as? String == "2026-01-31" && fields?["toDate"] as? String == "2026-02-01")
            #expect(page == 1 || page == 2)
            result = page == 1
                ? #"{"list":[{"merchantName":"餐厅","date":"2026-02-01","in":0,"amt":"-1.25"},{"merchantName":"充值","date":"2026-01-31","in":1,"amt":2}],"totalCount":"5"}"#
                : #"{"list":[{"merchantName":"商户","date":"2026-01-31","in":0,"amt":0}],"totalCount":5}"#
        case "/server/card/lossList":
            #expect(token == "finder" || token == "empty")
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            #expect(fields == ["idSerial":"00042"])
            result = token == "empty" ? "null" : #"[{"publishTime":"2026-12-27","address":"服务台","contactUsername":"联系人","tel":"01234567890"}]"#
        case "/server/card/pickupList":
            if token == "absent-list" { return reply(Data(CompatibilitySamples.absentCardList.utf8)) }
            if token == "wrong-list" { return reply(Data(CompatibilitySamples.wrongCardList.utf8)) }
            if token == "no-history" { return reply(Data(CompatibilitySamples.noPickupHistory.utf8)) }
            if token == "unavailable" { return reply(Data(#"{"success":false,"message":"服务维护"}"#.utf8)) }
            if token == "unauthorized" { return reply(Data(#"{"success":false,"code":401,"message":"没有查询到历史记录"}"#.utf8)) }
            #expect(token == "finder" || token == "empty")
            #expect(String(decoding: body, as: UTF8.self) == "{}")
            result = token == "empty" ? "[]" : #"[{"publishTime":"2026-12-27","username":"失主","idSerial":"00123"}]"#
        case "/server/card/pickup":
            #expect(token == "finder" || token == "reject-pickup")
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            #expect(fields == ["username":"失主","idSerial":"00123","address":"服务台","tel":"01234567890"])
            return reply(Data((token == "finder" ? #"{"success":true}"# : #"{"success":false}"#).utf8))
        case "/server/user/payConfig":
            #expect(token == "settings" || token == "hidden")
            result = token == "hidden" ? #"{"facePayDisable":true,"facePayEnable":true}"# : #"{"facePayEnable":false}"#
        case "/server/user/updateLimit":
            #expect(token == "physical" || token == "virtual")
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            let expected = token == "physical"
                ? ["type":"1","maxAmt":"12.25","maxAmtTotal":"50"]
                : ["type":"2","maxAmt":"0","maxAmtTotal":"80"]
            #expect(fields == expected)
            return reply(Data(#"{"success":true}"#.utf8))
        case "/server/user/password/check":
            #expect(token == "enable" || token == "deny")
            let fields = try? JSONDecoder().decode([String:String].self, from: body)
            #expect(fields?.count == 2 && fields?["id"] == "fixture")
            #expect(fields?["params"]?.allSatisfy(\.isHexDigit) == true)
            return reply(Data((token == "deny" ? #"{"success":false}"# : #"{"success":true}"#).utf8))
        case "/server/consume/transaction":
            #expect(token == "enable" || token == "disable")
            result = #""fixture-id""#
        case "/server/user/updateFacePay":
            #expect(token == "enable" || token == "disable")
            #expect(request.value(forHTTPHeaderField: "transactionId") == "fixture-id")
            let fields = try? JSONDecoder().decode([String:Bool].self, from: body)
            #expect(fields == ["facePayEnable": token == "enable"])
            return reply(Data(#"{"success":true}"#.utf8))
        case "/server/utilities/typeList":
            if token == "shared-check" { Self.checks.withLock { $0 += 1 } }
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
            if token == "path" || token == "shared-check" {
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
