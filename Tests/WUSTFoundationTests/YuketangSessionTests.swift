import Foundation
import Testing
@testable import WUSTFoundation
struct YuketangSessionTests {
    @Test func ticketOnlyGoesToWUSTOverHTTPS() throws {
        let path = "wust.yuketang.cn/edu_admin/university_cas_login/2783/?ticket=ST-test%2Babc"
        let url = try YuketangSession.callback("http://" + path)
        #expect(url.absoluteString == "https://" + path)
        for invalid in ["https://other.example/" + path, "https://user@" + path,
                        "http://" + path + "&ticket=other", "http://" + path + "#other"] {
            #expect(throws: YuketangError.invalidCallback) { try YuketangSession.callback(invalid) }
        }
    }
    @Test func verifiesCurrentAccountAndHandlesExpiration() throws {
        let valid = Data(#"{"success":true,"login_status":true,"data":{"user_number":"001"}}"#.utf8)
        let expired = Data(#"{"success":false,"login_status":false,"data":""}"#.utf8)
        #expect(try YuketangSession.verify(valid, studentID: "001"))
        #expect(try !YuketangSession.verify(expired, studentID: "001"))
        #expect(throws: YuketangError.accountMismatch) {
            try YuketangSession.verify(valid, studentID: "002")
        }
    }
}
