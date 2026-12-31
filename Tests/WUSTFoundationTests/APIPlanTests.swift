import Foundation
import Testing
@testable import WUSTFoundation

struct APIPlanTests {
    @Test func queryValuesRetainPrecisionAndIdentity() throws {
        for amount in [Int.min, -125, 0, 125, Int.max] {
            #expect(WUSTMoney(fen: amount).exactFen == amount)
        }
        #expect(WUSTMoney(yuan: Decimal(1) / 1000)?.exactFen == nil)
        #expect(WUSTMoney(yuan: .nan) == nil)
        let id = try #require(WUSTIdentifier<LaundryOrder>("00023"))
        #expect(id.rawValue == "00023")
        #expect(!String(reflecting: id).contains("00023"))
        #expect(WUSTIdentifier<LaundryOrder>(" ") == nil)
        #expect(AcademicDate(serviceDay: "2024-02-29")?.yyyyMMdd == "20240229")
        #expect(AcademicDate(serviceDay: "20250229") == nil)
        #expect(AcademicDate(serviceDay: "2024-02-29x") == nil)
    }

    @Test func typedQueryModelsPreserveMissingValuesAndSourceUnits() throws {
        let term = AcademicTerm(id: "001", name: "春季")
        #expect(term.identifier?.rawValue == "001")
        let data = Data(#"{"loanDate":"20240229","dueDate":"2025-02-29"}"#.utf8)
        let loan = try JSONDecoder().decode(LibraryLoan.self, from: data)
        #expect(loan.loanDay?.yyyyMMdd == "20240229")
        #expect(loan.loanDay?.serviceDay == "2024-02-29")
        let limits = CampusCardPaymentLimits(perTransaction: Decimal(5) / 100, daily: 100)
        #expect(limits.perTransactionMoney?.exactFen == 5 && limits.dailyMoney?.exactFen == 10_000)
        #expect(loan.dueDay == nil)
        #expect(loan.dueDate == "2025-02-29")
        let meter = CampusElectricityReading(address: "test", quantity: 3, price: Decimal(5) / 10,
                                             balance: nil, cardBalance: 0)
        #expect(meter.balanceMoney == nil)
        #expect(meter.estimatedBalanceMoney?.exactFen == 150)
        #expect(meter.cardBalanceMoney?.exactFen == 0)
    }

    @Test func boundedQueriesRequireConfirmedCompletion() async throws {
        let first = LibraryPage(currentPage: 1, pageSize: 1, totalPages: 2, totalItems: 2, items: ["A"])
        let values = try await first.fetchAllItems(operation: .libraryPage, maximumPages: 2) { cursor in
            #expect(cursor == .page(2))
            return LibraryPage(currentPage: 2, pageSize: 1, totalPages: 2, totalItems: 2, items: ["B"])
        }
        #expect(values == ["A", "B"])
        await #expect(throws: WUSTFailure.self) {
            try await first.fetchAllItems(operation: .libraryPage, maximumPages: 2) { _ in
                LibraryPage(currentPage: 3, pageSize: 1, totalPages: 3, totalItems: 3, items: ["C"])
            }
        }
        await #expect(throws: WUSTFailure.self) {
            try await first.fetchAllItems(operation: .libraryPage, maximumPages: 3) { _ in first }
        }
        await #expect(throws: WUSTFailure.self) {
            try await first.fetchAllItems(operation: .libraryPage, maximumPages: 1) { _ in
                Issue.record("Exceeded page budget")
                return first
            }
        }
    }
}

extension APIPlanTests {
    @Test @MainActor func cardPagingPreservesUnidentifiedRowsAndRejectsDrift() async throws {
        func page(_ number: Int, total: Int = 2, id: String? = nil, size: Int = 1) -> CampusCardTransactionPage {
            let row = CampusCardTransaction(merchantName: "食堂", date: "2026-03-01", amount: -15,
                                            balance: nil, summary: nil, createdAt: nil, transactionID: id, isDelayed: nil)
            return CampusCardTransactionPage(records: [row], totalCount: total, page: number, pageSize: size)
        }
        var calls = [Int]()
        let rows = try await CampusCardTransactionPage.fetchAllTransactions(maximumPages: 2) { number in
            calls.append(number)
            return page(number)
        }
        #expect(calls == [1, 2])
        #expect(rows.count == 2 && rows.first == rows.last)
        let first = page(1, id: "001")
        for second in [first, page(2, total: 3), page(2, id: "001"), page(2, size: 2)] {
            await #expect {
                try await CampusCardTransactionPage.fetchAllTransactions(maximumPages: 3) { $0 == 1 ? first : second }
            } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
        }
        await #expect {
            try await CampusCardTransactionPage.fetchAllTransactions(maximumPages: 1) { number in
                #expect(number == 1)
                return first
            }
        } throws: { ($0 as? WUSTFailure)?.code == .partial }
    }
}
