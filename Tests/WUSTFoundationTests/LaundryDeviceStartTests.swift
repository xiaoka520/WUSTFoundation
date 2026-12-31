import CoreImage
import Foundation
import ImageIO
import Testing
@testable import WUSTFoundation
struct LaundryDeviceStartTests {
    private var credential: LaundryCredential {
        LaundryCredential(userID: "fixture", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "fixture+token")
    }
    @Test func parsesOpaqueCodeWithoutOpeningScannedHost() throws {
        let code = try LaundryQRCode(scannedText: " https://untrusted.invalid/scan?NQT=a%2Bb%26c%3Dd&other=x ")
        #expect(code.nqt == "a+b&c=d")
        #expect(try LaundryQRCode(scannedText: "\(DeviceHosts.laundryScheme)://device?NQT=a+b").nqt == "a+b")
        #expect(String(describing: code) == "LaundryQRCode")
        #expect(String(reflecting: code) == "LaundryQRCode")
    }
    @Test(arguments: ["", "NQT=x", "https://fixture.invalid/?nqt=x", "https://fixture.invalid/?NQT=",
                      "https://fixture.invalid/?NQT=a&NQT=b", "https://fixture.invalid/?NQT=%0A"])
    func rejectsInvalidQRCode(text: String) {
        #expect(throws: LaundryDeviceStartError.invalidQRCode) { try LaundryQRCode(scannedText: text) }
    }
    @Test func decodesActualQRCodeImageWithVision() throws {
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("https://fixture.invalid/?NQT=vision%2Bcode".utf8), forKey: "inputMessage")
        let qr = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
            .transformed(by: CGAffineTransform(translationX: 40, y: 40))
        let canvas = CGRect(x: 0, y: 0, width: qr.extent.width + 80, height: qr.extent.height + 80)
        let image = qr.composited(over: CIImage(color: .white).cropped(to: canvas))
        let cgImage = try #require(CIContext().createCGImage(image, from: canvas))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(try LaundryQRCodeReader().read(imageData: data as Data).nqt == "vision+code")
        #expect {
            try LaundryQRCodeReader().read(imageData: Data("invalid image".utf8))
        } throws: { ($0 as? WUSTFailure)?.code == .invalidImage }
    }
    @Test func imageReaderRejectsOversizedDimensionsAndKeepsAllDistinctCodes() throws {
        func png(_ image: CIImage) throws -> Data {
            try #require(CIContext().pngRepresentation(of: image, format: .RGBA8,
                                                       colorSpace: CGColorSpaceCreateDeviceRGB()))
        }
        func code(_ value: String, offset: CGFloat) throws -> CIImage {
            let message = Data("https://fixture.invalid/?NQT=\(value)".utf8)
            let qr = try #require(CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": message])?.outputImage)
            return qr.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
                .transformed(by: CGAffineTransform(translationX: offset, y: 60))
        }
        let reader = LaundryQRCodeReader()
        let white = CIImage(color: .white)
        let canvas = white.cropped(to: CGRect(x: 0, y: 0, width: 840, height: 420))
        let left = try code("first", offset: 60)
        let right = try code("second", offset: 480)
        let both = try png(left.composited(over: right.composited(over: canvas)))
        #expect(try Set(reader.payloads(imageData: both)).count == 2)
        #expect { try reader.read(imageData: both) } throws: { ($0 as? WUSTFailure)?.code == .ambiguous }
        #expect(throws: OTPQRCodeError.ambiguousQRCodes) { try OTPQRCodeImporter.decodePayload(fromImageData: both) }
        let wide = try png(white.cropped(to: CGRect(x: 0, y: 0, width: 16_385, height: 1)))
        #expect { try reader.read(imageData: wide) } throws: { ($0 as? WUSTFailure)?.code == .invalidImage }
        #expect(throws: OTPQRCodeError.invalidImage) { try OTPQRCodeImporter.decodePayload(fromImageData: wide) }
    }
    @Test func signatureMatchesIndependentGoldenVector() {
        let headers = LaundryAppSignature.headers(token: "fixture+token", path: "/goods/scan/v2",
                                                  timestampMilliseconds: 1_700_000_000_123)
        #expect(headers == ["Authorization": "fixture+token", "Version": "1.60.3", "channel": "android_app",
                            "timestamp": "1700000000123",
                            "sign": "6d40b8b1ea0e7862643206b7e44a96bb4ae2d71d1d62dff3014fa26d5f7330cc"])
    }
    @Test func scanToPaymentUsesSelectedSKUAndOrderID() async throws {
        let fixture = LaundryStartFixture()
        let service = fixture.service()
        let options = try await service.fetchOptions(qrCode: LaundryQRCode(nqt: "opaque+code&tail=x"), credential: credential)
        #expect(fixture.records.map(\.path) == ["/goods/scan/v2", "/goods/normal/details", "/goods/normal/skus"])
        #expect(options.scannedDevice.id == "123")
        #expect(options.device.organizationID == "456")
        #expect(options.modes.map(\.price) == ["4.00", "6.5"])
        let prepared = try await service.prepareStart(options: options, modeID: "790", credential: credential)
        #expect(prepared.trade.orderID == "order-fixture")
        #expect(prepared.payment.prepayParameters == "opaque+payment&data=fixture")
        #expect(String(reflecting: prepared.payment) == "LaundryPayment")
        let records = fixture.records
        let scan = try #require(records.first)
        #expect(scan.fields["NQT"] == "opaque+code&tail=x")
        for record in records {
            #expect(record.url.host == DeviceHosts.laundryAPI)
            #expect(record.method == "POST")
            #expect(record.fields["token"] == "fixture+token")
            #expect(record.contentType == "application/x-www-form-urlencoded")
            let timestamp = try #require(record.headers["timestamp"].flatMap(Int64.init))
            let expected = LaundryAppSignature.headers(token: "fixture+token", path: record.path,
                                                       timestampMilliseconds: timestamp)
            for (key, value) in expected { #expect(record.headers[key.lowercased()] == value) }
        }
        let trade = try #require(records.first { $0.path == "/trade/create" })
        #expect(trade.fields["promotions"] == "[]")
        let items = try JSONDecoder().decode([[String: String]].self, from: Data(try #require(trade.fields["items"]).utf8))
        #expect(items == [["amount": "1", "goodsId": "123", "num": "1", "skuId": "790", "soldType": "1"]])
        let pay = try #require(records.last)
        #expect(pay.path == "/pay/unify/prePay")
        #expect(pay.fields["orderNo"] == "order-fixture")
        #expect(pay.fields["orderNo"] != prepared.trade.tradeNo)
        #expect(pay.fields["payType"] == "1501")
        let snapshot = try await service.fetchStartStatus(orderID: prepared.trade.orderID, credential: credential)
        #expect(snapshot.order.orderStatus == 2)
        #expect(snapshot.order.id == "order-fixture")
    }
    @Test func rejectsWrongModeOrUnsupportedPaymentBeforeCreatingOrder() async throws {
        for scenario in [LaundryStartFixture.Scenario.normal, .unsupportedPayment] {
            let fixture = LaundryStartFixture(scenario: scenario)
            let service = fixture.service()
            let options = try await service.fetchOptions(qrCode: LaundryQRCode(nqt: "code"), credential: credential)
            await #expect {
                try await service.prepareStart(options: options, modeID: "999", credential: credential)
            } throws: { ($0 as? WUSTFailure)?.code == .input }
            #expect(fixture.records.count == 3)
        }
    }
    @Test func prepaymentFailurePreservesOrderAndResumeDoesNotCreateAnother() async throws {
        let fixture = LaundryStartFixture(scenario: .rejectFirstPayment)
        let service = fixture.service()
        let options = try await service.fetchOptions(qrCode: LaundryQRCode(nqt: "code"), credential: credential)
        do {
            _ = try await service.prepareStart(options: options, modeID: "789", credential: credential)
            Issue.record("Expected prepayment failure")
        } catch let failure as WUSTFailure {
            let binding = try #require(failure.pendingPayment)
            #expect(binding.orderID == "order-fixture")
            #expect(failure.recovery == .checkResult)
            #expect(failure.diagnosticCopy.pendingPayment == nil)
            #expect(!String(reflecting: failure).contains("order-fixture"))
            _ = try await service.preparePayment(binding: binding, credential: credential)
        }
        #expect(fixture.records.filter { $0.path == "/trade/create" }.count == 1)
        #expect(fixture.records.filter { $0.path == "/pay/unify/prePay" }.count == 2)
    }
    @Test func validatesResponsesAndExpiredCredentials() async throws {
        for scenario in [LaundryStartFixture.Scenario.expired, .mismatchedDevice, .duplicateModes] {
            let fixture = LaundryStartFixture(scenario: scenario)
            let service = fixture.service()
            do {
                _ = try await service.fetchOptions(qrCode: LaundryQRCode(nqt: "code"), credential: credential)
                Issue.record("Expected rejection for \(scenario)")
            } catch {
                let failure = try #require(error as? WUSTFailure)
                #expect(failure.code == (scenario == .expired ? .expired : .format))
            }
            #expect(!fixture.records.contains { $0.path == "/trade/create" })
        }
    }
    @Test func bindsCampusCardAndRestoresItAfterFailure() async throws {
        let fixture = LaundryStartFixture(scenario: .rejectFirstPayment, payTypes: [27])
        let service = fixture.service()
        let options = try await service.fetchOptions(qrCode: LaundryQRCode(nqt: "code"), credential: credential)
        do {
            _ = try await service.prepareStart(options: options, modeID: "789", credential: credential)
            Issue.record("Expected first prepayment rejection")
        } catch let failure as WUSTFailure {
            let binding = try #require(failure.pendingPayment)
            #expect(binding.method.rawValue == 1501)
            #expect(binding.orderID == "order-fixture")
            let restored = try JSONDecoder().decode(LaundryPaymentBinding.self, from: JSONEncoder().encode(binding))
            _ = try await service.preparePayment(binding: restored, credential: credential)
        }
        let payments = fixture.records.filter { $0.path == "/pay/unify/prePay" }
        #expect(payments.count == 2)
        #expect(payments.allSatisfy { $0.fields["payType"] == "1501" && $0.fields["orderNo"] == "order-fixture" })
        #expect(fixture.records.filter { $0.path == "/trade/create" }.count == 1)
    }
    @Test func usesCampusCardRegardlessOfGenericServerMethods() async throws {
        let fixture = LaundryStartFixture(payTypes: [13, 27])
        let service = fixture.service()
        let options = try await service.fetchOptions(qrCode: LaundryQRCode(nqt: "code"), credential: credential)
        await #expect {
            try await service.prepareStart(options: options, modeID: "789",
                                           paymentMethod: LaundryPaymentMethod(rawValue: 99), credential: credential)
        } throws: { ($0 as? WUSTFailure)?.code == .input }
        #expect(fixture.records.count == 3)
        let prepared = try await service.prepareStart(options: options, modeID: "789",
                                                     paymentMethod: LaundryPaymentMethod(rawValue: 1501), credential: credential)
        #expect(prepared.binding.method.rawValue == 1501)
        #expect(fixture.records.last?.fields["payType"] == "1501")
    }
    @Test func sendsOnlyExplicitPromotionsAndDoesNotRetryCreateOnTimeout() async throws {
        let fixture = LaundryStartFixture(scenario: .tradeTimeout)
        let service = fixture.service()
        let promotion = LaundryPromotion(organizationID: "456", oldPromotionID: "888")
        await #expect {
            try await service.createTrade(goodsID: "123", modeID: "789", promotions: [promotion], credential: credential)
        } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.reason == .network(.timedOut) && failure.recovery == .checkResult
        }
        #expect(fixture.records.count == 1)
        let form = try #require(fixture.records.first?.fields["promotions"])
        let promotions = try JSONDecoder().decode([[String: String]].self, from: Data(form.utf8))
        #expect(promotions == [["orgId": "456", "oldPromotionId": "888", "assetId": "0", "promotionId": "0", "promotionType": "4"]])
    }
}
private final class LaundryStartFixture: @unchecked Sendable {
    enum Scenario: Sendable { case normal, unsupportedPayment, rejectFirstPayment, expired, mismatchedDevice, duplicateModes, tradeTimeout }
    struct Record {
        let url: URL
        var path: String { url.path }
        let method: String?
        let contentType: String?
        let headers: [String: String]
        let fields: [String: String]
    }
    private let lock = NSLock()
    private var captured: [Record] = []
    private var paymentCount = 0
    private let scenario: Scenario
    private let payTypes: [Int]
    private let id = UUID().uuidString
    private var session: URLSession?
    init(scenario: Scenario = .normal, payTypes: [Int] = [13]) { self.scenario = scenario; self.payTypes = payTypes }
    deinit { session?.invalidateAndCancel(); LaundryStartRegistry.shared.remove(id) }
    var records: [Record] { lock.withLock { captured } }
    func service() -> LaundryDeviceStartService {
        LaundryStartRegistry.shared.add(self, id: id)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LaundryStartProtocol.self]
        config.httpAdditionalHeaders = ["X-Laundry-Fixture-ID": id]
        let session = URLSession(configuration: config)
        self.session = session
        return LaundryDeviceStartService(session: session)
    }
    func reply(to request: URLRequest, body: Data) throws -> Data {
        try lock.withLock {
            let url = try #require(request.url)
            var form = URLComponents()
            form.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            let fields = Dictionary(uniqueKeysWithValues: (form.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            captured.append(Record(url: url, method: request.httpMethod,
                                   contentType: request.value(forHTTPHeaderField: "Content-Type"),
                                   headers: Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }),
                                   fields: fields))
            guard url.host == DeviceHosts.laundryAPI, fields["token"] == "fixture+token" else { throw URLError(.badURL) }
            if scenario == .expired { return Data(#"{"code":2,"data":null}"#.utf8) }
            let payload: String
            switch url.path {
            case "/goods/scan/v2": payload = #"{"id":"123","shopId":456,"categoryName":"洗衣机","type":"normal"}"#
            case "/goods/normal/details":
                payload = """
                {"goodsId":\(scenario == .mismatchedDevice ? 124 : 123),"name":"测试洗衣机","orgId":456,"orgName":"测试门店","payTypes":[\((scenario == .unsupportedPayment ? [] : payTypes).map(String.init).joined(separator: ","))]}
                """
            case "/goods/normal/skus":
                payload = """
                [{"skuId":789,"name":"标准洗","price":"4.00","stockState":1},{"skuId":"\(scenario == .duplicateModes ? 789 : 790)","name":"加强洗","price":6.5}]
                """
            case "/trade/create":
                if scenario == .tradeTimeout { throw URLError(.timedOut) }
                payload = #"{"tradeType":1,"tradeNo":"trade-not-order-id","orderId":"order-fixture"}"#
            case "/pay/unify/prePay":
                paymentCount += 1
                if scenario == .rejectFirstPayment && paymentCount == 1 { return Data(#"{"code":42,"data":null}"#.utf8) }
                payload = #"{"exist":false,"gateway":"alipay","prepayParam":"opaque+payment&data=fixture"}"#
            case "/order/detail": payload = #"{"id":"order-fixture","orderType":1,"orderStatus":2,"machineName":"测试洗衣机"}"#
            default: throw URLError(.unsupportedURL)
            }
            return Data("{\"code\":0,\"data\":\(payload)}".utf8)
        }
    }
}
private final class LaundryStartRegistry: @unchecked Sendable {
    static let shared = LaundryStartRegistry()
    private let lock = NSLock()
    private final class Entry { weak var fixture: LaundryStartFixture?; init(_ fixture: LaundryStartFixture) { self.fixture = fixture } }
    private var entries: [String: Entry] = [:]
    func add(_ fixture: LaundryStartFixture, id: String) { lock.withLock { entries[id] = Entry(fixture) } }
    func remove(_ id: String) { lock.withLock { _ = entries.removeValue(forKey: id) } }
    func get(_ id: String) -> LaundryStartFixture? { lock.withLock { entries[id]?.fixture } }
}
private final class LaundryStartProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let id = try #require(request.value(forHTTPHeaderField: "X-Laundry-Fixture-ID"))
            let fixture = try #require(LaundryStartRegistry.shared.get(id))
            let data = try fixture.reply(to: request, body: bodyData())
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200,
                                                       httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    private func bodyData() throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}

@Test func sameAccountCannotSubmitTwoPaymentsDuringTokenRefresh() async throws {
    let original = LaundryCredential(userID: "one", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "old")
    let refreshed = LaundryCredential(userID: "one", firstVerifiedAt: .now, lastVerifiedAt: .now, token: "new")
    try await LaundryMutations.shared.perform(.order("111"), for: original) {
        await #expect {
            try await ShowerPaymentService().prepareCampusCardPayment(orderID: "111", credential: refreshed)
        } throws: { ($0 as? WUSTFailure)?.code == .busy }
        await #expect {
            try await LaundryDeviceStartService().preparePayment(orderID: "111", credential: refreshed)
        } throws: { ($0 as? WUSTFailure)?.code == .busy }
    }
}
