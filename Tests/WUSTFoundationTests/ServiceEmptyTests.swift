import Foundation
import Testing
@testable import WUSTFoundation

/// Empty collections are valid only when the endpoint still supplies its success envelope or table.
struct ServiceEmptyTests {
    @Test func missingTeachingPagesAreNotEmptyReports() throws {
        let blank = "<html><body>　</body></html>"
        let day = try AcademicDate(yyyyMMdd: "20261105")
        #expect(throws: WUSTFailure.self) { try TeachingCalendarParser().parse(from: blank, referenceDate: day) }
        #expect(throws: WUSTFailure.self) { try GradeParser().parse(from: blank) }
        #expect(throws: WUSTFailure.self) { try ExamParser().parse(from: blank, query: ExamQuery(termID: "sample")) }
        #expect(throws: WUSTFailure.self) { try CreditProgressParser().parse(from: blank) }
        #expect(throws: WUSTFailure.self) { try TrainingPlanParser().parseAll(from: blank) }
        #expect(throws: WUSTFailure.self) { try StudentInfoParser().parse(from: blank) }
        #expect(throws: TeachingEvaluationError.invalidPage) { try EvaluationPage.batches(blank) }
        #expect(throws: TimetableError.tableNotFound) {
            try TimetableParser().parseCore(from: blank, term: TimetableHTML.term, maxWeek: 20, maxSection: 12)
        }
    }

    @Test func campusListsRequireSourceEvidence() throws {
        let source = NoticeSource.academicAffairs
        let blank = "<html><body></body></html>"
        #expect(throws: WUSTFailure.self) {
            try NoticeListParser().parse(from: blank, source: source, sourceURL: source.listURL)
        }
        #expect(throws: CampusShuttleError.invalidSchedule) { try CampusShuttleParser().parse(blank) }
        #expect(try PersonalCenterService.scenes(from: "<script>const x = {tabList:'[]'}</script>").isEmpty)
        #expect(throws: (any Error).self) { try PersonalCenterService.scenes(from: blank) }
        let payload = Data(#"{"code":0,"data":{"cj":[]}}"#.utf8)
        let type = SecondClassResponse<SecondClassGrades>.self
        #expect(try JSONDecoder().decode(type, from: payload).data.cj.isEmpty)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(type, from: Data(#"{"code":0,"data":{}}"#.utf8))
        }
        #expect(throws: LibraryError.self) { try LibraryService.statistics([:]) }
        #expect(try LibraryService.statistics(["loanCount": .integer(0)]).loanCount == 0)
    }

    @Test func emptyInventoryIsNotAnUnknownDevice() throws {
        let empty = try JSONDecoder().decode(LaundryShopPage.self, from: Data(#"{"total":0,"items":[]}"#.utf8))
        #expect(empty.items.isEmpty)
        let missing = Data("{}".utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(LaundryShopPage.self, from: missing) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(UtilityClient.Device.self, from: missing) }
        // The settlement endpoint returns an empty object until an order number is assigned.
        let pending = try JSONDecoder().decode(ShowerSettlement.self, from: missing)
        #expect(pending.orderID == nil && pending.orderStatus == nil && !pending.isPaid)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ShowerSettlement.self, from: Data(#"{"orderStatus":"bad"}"#.utf8))
        }
    }
}
