import Foundation
import Testing
@testable import WUSTFoundation

struct ResponseDetailTests {
    @Test func teachingParserFailuresRetainSchemaWithoutValues() {
        let cases: [(WUSTOperation, any Error, WUSTErrorCode, String)] = [
            (.grade, GradeError.formNotFound, .missing, "form"),
            (.grade, GradeError.unsupportedForm, .format, "form"),
            (.grade, GradeError.unsupportedPagination, .partial, "pagination"),
            (.exam, ExamError.unsupportedPagination, .partial, "pagination"),
            (.exam, ExamError.invalidTableStructure, .format, "table"),
            (.timetable, TimetableError.formNotFound, .missing, "form"),
            (.trainingPlan, TrainingPlanError.titleNotFound, .missing, "title"),
            (.credits, CreditProgressError.invalidNumber("private-value"), .format, "table.number"),
            (.libraryPage, LibraryError.payloadFailure(.inconsistentPageCount), .inconsistent, "pageCount"),
            (.libraryPage, LibraryError.invalidBooklistID, .input, "booklistID"),
            (.libraryPage, LibraryError.ssoFailed(.unrecognizedPage), .unexpectedContent, "sso"),
            (.inbox, ChaoxingCourseError.invalidPagination, .inconsistent, "pagination")
        ]
        for (operation, error, code, path) in cases {
            let failure = operation.failure(for: error)
            #expect(failure.code == code && failure.fieldPath.joined(separator: ".") == path)
            #expect(!failure.requiresReauthentication)
            #expect(!String(reflecting: failure).contains("private-value"))
        }
    }

    @Test func fieldKindsSurviveTypedDecodingAndPublicBoundary() async throws {
        struct Row: Decodable { let amount: Int64 }
        struct Page: Decodable { let items: [Row] }
        let cases: [(String, WUSTErrorCode, WUSTDiagnosticEvent.FieldKind?, WUSTDiagnosticEvent.FieldKind)] = [
            ("{}", .missing, nil, .missing),
            (#"{"amount":null}"#, .null, .number, .null),
            (#"{"amount":true}"#, .type, .number, .boolean),
            (#"{"amount":"private-value"}"#, .type, .number, .string)
        ]
        for (row, code, expected, actual) in cases {
            let events = TestLocked<[WUSTDiagnosticEvent]>([])
            let data = Data(#"{"items":[\#(row)]}"#.utf8)
            await #expect {
                try await WUSTOperation.balance.perform(diagnostics: { event in events.withLock { $0.append(event) } }) {
                    try WUSTOperation.balance.decode(Page.self, from: data)
                }
            } throws: {
                guard let failure = $0 as? WUSTFailure else { return false }
                return failure.code == code && failure.fieldPath == ["items", "?", "amount"]
                    && failure.expectedField == expected && failure.actualField == actual
            }
            let recorded = events.withLock { $0 }
            #expect(!recorded.isEmpty && recorded.allSatisfy { $0.expectedField == expected && $0.actualField == actual })
            #expect(!String(reflecting: recorded).contains("private-value"))
        }
    }

    @Test func interruptedHomeworkPreservesEarlierRowsAndHttpFailure() async throws {
        let url = try #require(URL(string: "https://example.invalid/tasks"))
        let course = ChaoxingCourse(name: "示例", course: "1", clazz: "1", cpi: "1", entry: url)
        let result = try await ChaoxingCourses.collect([course]) { _, icon in
            guard icon == .homework else { return ([], nil) }
            return try await ChaoxingCourses.homeworkPages(url) { current in
                guard current == url else { throw ChaoxingInboxError.unexpectedStatusCode(403) }
                let task = ChaoxingCourseTask(courseName: "示例", title: "保留已读任务", icon: icon,
                                              deadline: nil, remainingText: nil)
                return .init(tasks: [task], issue: nil, rows: 1, total: 2, number: 1,
                             pages: 2, next: url.appendingPathComponent("2"))
            }
        }
        #expect(result.assignments.count == 1)
        #expect(result.missingLists.first?.failureReason == .http(403))
    }

    @Test func manualObjectAndUnknownInboxTypeAreSanitized() {
        #expect { try WUSTOperation.balance.object(Data("[]".utf8)) } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.expectedField == .object && failure.actualField == .array
        }
        let issue = ChaoxingInboxResponseIssue(page: 4, httpStatus: 200, reason: .invalidList, valueType: "private-value")
        let failure = WUSTOperation.inbox.failure(for: ChaoxingInboxError.response(issue))
        #expect(failure.expectedField == .array && failure.actualField == .other)
        #expect(!String(reflecting: failure).contains("private-value"))
    }
}
