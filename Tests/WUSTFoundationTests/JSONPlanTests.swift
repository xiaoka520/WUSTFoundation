import Foundation
import Testing
@testable import WUSTFoundation

struct JSONPlanTests {
    @Test func ptaScalarVariantsAndRequiredDeadline() throws {
        func load(_ extra: String) throws -> [PTATask] {
            let json = """
            {"total":"1","problemSets":[{"id":12,"type":"FUTURE","name":"sample",
            "organizationName":"武汉科技大学","startAt":"1700000000"\(extra)}],
            "userGroupsByProblemSetId":{"12":{"items":[{"id":7,"name":"group"}]}},
            "examIdByProblemSetId":{"12":99}}
            """
            return try WUSTOperation.ptaTasks.decode(PTAPage.self, from: Data(json.utf8)).tasks()
        }
        let task = try #require(load(#","endAt":1700000010000"#).first)
        #expect(task.deadline == Date(timeIntervalSince1970: 1_700_000_010))
        #expect(task.groups.first?.id == "7")
        #expect(task.type == "FUTURE")
        #expect(task.hasStarted == true)
        for (extra, expected) in [("", WUSTFailureReason.missing), (#","endAt":null"#, .null),
                                  (#","endAt":"""#, .format), (#","endAt":true"#, .type),
                                  (#","endAt":"1699999999""#, .inconsistent)] {
            do {
                _ = try load(extra)
                Issue.record("Invalid deadline accepted")
            } catch let failure as WUSTFailure {
                #expect(failure.reason == expected)
                #expect(failure.fieldPath.last == "endAt")
            }
        }
        let empty = Data(#"{"total":"0","problemSets":[]}"#.utf8)
        #expect(try JSONDecoder().decode(PTAPage.self, from: empty).tasks().isEmpty)
    }

    @Test func taskFlagsDatesAndRawStatus() throws {
        let url = try #require(URL(string: "https://example.invalid/"))
        let course = ChaoxingCourse(name: "sample", course: "1", clazz: "2", cpi: "3", entry: url)
        func load(_ row: String) throws -> [ChaoxingCourseTask] {
            let json = #"{"status":" TRUE ","data":[\#(row)]}"#
            return try course.tasks(Data(json.utf8), icon: .exam)
        }
        #expect(try load("").isEmpty)
        let row = try #require(load(#"{"title":"sample","stuStatus":"98","taskStatus":99,"endTime":1700000000}"#).first)
        #expect(row.deadline == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(row.taskStatus == 99 && row.studentStatus == 98)
        #expect(try load(#"{"title":"sample","endTime":0}"#).first?.deadline == nil)
        for field in [#""stuStatus":true"#, #""endTime":"broken""#, #""taskStatus":[] "#, #""stuStatus":4"#] {
            #expect(throws: WUSTFailure.self) { try load(#"{"title":"sample",\#(field)}"#) }
        }
        #expect(try ZHSListPage.Row.date("1700000000") == ZHSListPage.Row.date("1700000000000"))
        #expect(try ZHSListPage.Row.date("2023-11-14T22:13:20Z") == row.deadline)
        #expect(throws: ZhihuishuListFailure.invalidDate) { try ZHSListPage.Row.date("2026-02-30 12:30:01") }
        #expect(try ZHSListPage.optionalInteger("false", flag: true) == 0)
        #expect(try ZHSListPage.optionalInteger(true, flag: true) == 1)
        #expect(throws: ZhihuishuListFailure.invalidStatus) { try ZHSListPage.optionalInteger("x") }
    }

    @Test func orderPlaceholderIsObservableAndAmountIsExact() throws {
        func decode(_ time: String, _ price: String) throws -> LaundryOrder {
            let json = #"{"id":9,"orderType":"1","orderStatus":"901","createTime":\#(time),"payPrice":\#(price)}"#
            return try JSONDecoder().decode(LaundryOrder.self, from: Data(json.utf8))
        }
        let order = try decode("\"2026-02-30 09:00:00\"", "\"123456789012345.67\"")
        #expect(order.orderStatus == 901 && order.hasInvalidCreationTime)
        #expect(order.payPrice == JSONScalar.decimal("123456789012345.67"))
        #expect(try !decode("null", "0").hasInvalidCreationTime)
        #expect(throws: DecodingError.self) { try decode("true", "10") }
        #expect(throws: DecodingError.self) { try decode("null", "\"1元\"") }
    }
}

extension JSONPlanTests {
    @Test func profileFlagsAndIdentifierIsolation() throws {
        func verify(_ fields: String, _ student: String = "123") throws -> Bool {
            try YuketangSession.verify(Data(fields.utf8), studentID: student)
        }
        let loggedIn = #"{"success":"TRUE","login_status":1,"data":{"user_number":123}}"#
        #expect(try verify(loggedIn))
        #expect(throws: YuketangError.accountMismatch) { try verify(loggedIn, "00123") }
        #expect(try !verify(#"{"success":true,"login_status":"0","data":""}"#))
        for body in [#"{"success":0,"login_status":1}"#, #"{"success":true,"login_status":"yes"}"#,
                     #"{"success":true,"login_status":true,"data":{"user_number":" "}}"#] {
            #expect(throws: WUSTFailure.self) { try verify(body) }
        }
    }

    @Test func meterCannotSilentlyEstimateOverInvalidBalance() throws {
        func read(_ extra: String) throws -> CampusElectricityReading {
            let body = #"{"templateList":[{"code":"quantity","unit":"度","value":"25.3"},\#(extra)]}"#
            return try JSONDecoder().decode(CampusMeterAccount.self, from: Data(body.utf8)).reading(address: "sample")
        }
        #expect(try read(#"{"code":"balance","unit":"元","value":0}"#).balance == 0)
        #expect(try read(#"{"code":"balance","unit":"元","value":null}"#).balance == nil)
        for bad in [#"{"code":"balance","unit":"元","value":"42元"}"#,
                    #"{"code":"price","unit":"元/度","value":"-1.20"}"#,
                    #"{"code":"quantity","unit":"度","value":"2"}"#] {
            #expect(throws: WUSTFailure.self) { try read(bad) }
        }
    }
}

extension JSONPlanTests {
    @Test func unknownTaskStatusPreservesEvidenceWithoutInventingCompletion() throws {
        let course = ZhihuishuCourse(kind: .flipped, name: "示例", courseID: "1", recruitID: nil)
        let row = try JSONDecoder().decode(ZHSListPage.Row.self, from: Data(#"{"id":"7","name":"示例","status":99}"#.utf8))
        var collection = ZHSTaskCollection(courses: [course])
        do {
            _ = try row.task(in: course, kind: .assignment)
            Issue.record("Unknown status must not hide a task")
        } catch {
            collection.record(.tasks(course, .assignment), error)
        }
        let result = try collection.result()
        #expect(!result.isComplete)
        #expect(result.issues.first?.reason == .invalidStatus)
        #expect(result.issues.first?.unrecognizedTaskStatus == 99)
    }
}
