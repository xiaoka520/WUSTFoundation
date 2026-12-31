import Foundation
import Testing
@testable import WUSTFoundation

@Test func semanticNoticeLinksPreserveDirectionAndRejectConflicts() throws {
    let source = NoticeSource.academicAffairs
    func parse(_ links: String) throws -> NoticePage {
        try NoticeListParser().parse(from: CompatibilitySamples.notices(links), source: source, sourceURL: source.listURL)
    }
    let link = #"<a href="/tzgg/3.htm" rel="next">›</a>"#
    let page = try parse(link)
    #expect(page.items.count == 1)
    #expect(page.next == .url(source.listURL.deletingLastPathComponent().appendingPathComponent("tzgg/3.htm")))
    #expect(page.totalPages == nil)
    #expect(throws: WUSTFailure.self) { try parse(link + #"<a href="/tzgg/4.htm">下　页</a>"#) }
    #expect(throws: WUSTFailure.self) { try parse(#"<a rel="next" href="https://example.invalid/tzgg/2.htm">›</a>"#) }
}

@Test func flexibleFieldsKeepUnknownStatesAndExactAmounts() throws {
    func decode<T: Decodable>(_ type: T.Type, _ source: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(source.utf8))
    }
    let settlement = try decode(ShowerSettlement.self, #"{"orderId":123,"orderStatus":"987"}"#)
    #expect(settlement.orderID == "123" && settlement.orderStatus == 987 && !settlement.isPaid)
    let device = try decode(LaundryDeviceDetails.self,
        #"{"goodsId":"001","orgId":2,"name":"sample","payTypes":[1,"2"],"supportAppUserFinish":"TRUE"}"#)
    #expect(device.goodsID == "001" && device.payTypes == [1, 2] && device.supportAppUserFinish == true)
    #expect(throws: DecodingError.self) {
        try decode(LaundryDeviceMode.self, #"{"skuId":"1","name":"sample","price":"1.25oops"}"#)
    }
    #expect(throws: WUSTFailure.self) {
        try decode(CampusCardBalanceAccount.self, #"{"typeCode":1,"typeName":"sample","balance":"invalid"}"#)
    }
    #expect(JSONScalar.decimal("123456789012345678901234567890123456789") == nil)
}

@Test func pageBoundsDoNotOverflowOrInventAnotherPage() throws {
    let bounds = try #require(PageBounds(page: Int.max, size: 1, total: Int.max))
    #expect(bounds.next == nil && bounds.expected == 1)
    #expect(PageBounds(page: 1, size: 0, total: 2) == nil)
    let empty = try JSONDecoder().decode(LaundryShopPage.self, from: Data(#"{"total":"0","items":[]}"#.utf8))
    #expect(empty.next == .end)
    let page = LibraryPage(currentPage: 1, pageSize: 1, totalPages: 2, totalItems: 2, items: ["1"])
    #expect(page.next == .page(2))
}

@Test func deviceIdentityAndUnknownStateSurviveMixedRepresentations() throws {
    let row = try JSONDecoder().decode(LaundryWasher.self, from: Data(#"{"id":12,"name":"sample","workStatus":"999"}"#.utf8))
    #expect(row.id == "12" && row.state == .unknown(999))
    #expect(throws: WUSTFailure.self) {
        try JSONDecoder().decode(LaundryShop.self, from: Data(#"{"id":"001","name":"sample","machineCount":"2","freeMachine":3}"#.utf8))
    }
}
