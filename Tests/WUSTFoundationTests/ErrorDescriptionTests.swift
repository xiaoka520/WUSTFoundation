import Foundation
import Testing
@testable import WUSTFoundation

struct ErrorDescriptionTests {
    @Test func distinguishesResponseFailuresWithoutExposingInput() throws {
        #expect(throws: AuthServerLoginError.responseFailure(.invalidEncoding)) {
            try AuthServerLoginService.decodePage(Data([0xff]))
        }
        let issue = ChaoxingInboxResponseIssue(page: 2, httpStatus: 200, reason: .repeatedCursor, valueType: "sensitive")
        let message = ChaoxingInboxError.response(issue).localizedDescription
        #expect(message.contains("第 2 页"))
        #expect(message.contains("标识重复"))
        #expect(!message.contains("sensitive"))
        let rejected = AuthServerPasswordRecoveryError.rejected(code: "secret", message: "sensitive", retryAfterSeconds: nil)
        #expect(!rejected.localizedDescription.contains("secret"))
        #expect(!rejected.localizedDescription.contains("sensitive"))
        #expect(LaundryQueryError.responseFailure(.invalidTrade).localizedDescription.contains("订单号"))
    }

    @Test func bothDirectoryFailuresRetainTheirReasons() {
        var collection = ZHSTaskCollection()
        collection.record(.directory(.shared), ZhihuishuCourseError.timedOut)
        collection.record(.directory(.flipped), ZhihuishuListFailure.invalidCourse)
        #expect(throws: ZhihuishuCourseError.directoriesFailed(shared: .timedOut, flipped: .invalidCourse)) {
            try collection.result()
        }
    }
}
