import Foundation
import Testing
@testable import WUSTFoundation
struct PTATests {
    @Test func scopedSets() throws {
        let data = Data("""
        {"total":4,"problemSets":[
          {"id":"11","name":"测验4","organizationName":"武汉科技大学","type":"EXERCISE",
           "startAt":"2026-12-28T16:00:00Z","endAt":"2027-01-03T15:59:00.123Z"},
          {"id":"12","name":"武汉科技大学测验","organizationName":"其他大学"},
          {"id":"13","name":"测验","ownerNickname":"wust"},
          {"id":"14","type":"BOOK","organizationName":"武汉科技大学"}],
         "examIdByProblemSetId":{"11":"1"},
         "userGroupsByProblemSetId":{"11":{"items":[{"id":"2","name":"教学班","type":"CLASS"}]}},
         "homeworkByProblemSetId":{"11":{"peerReviewConfig":{"submitDeadline":"2027-01-01T10:00:00Z"}}}}
        """.utf8)
        let tasks = try JSONDecoder().decode(PTAPage.self, from: data).tasks()
        #expect(tasks.map(\.id) == ["11"])
        let task = try #require(tasks.first)
        #expect(task.groups.first?.name == "教学班")
        #expect(task.hasStarted == true)
        #expect(task.submitDeadline != nil)
        #expect(task.status(at: try #require(task.startTime)) == .open)
        #expect(task.status(at: try #require(task.deadline)) == .closed)
    }
    @Test func tencentSpriteUsesTopOriginAndInteriorTexture() throws {
        let background = try #require(Bundle.module.url(forResource: "background", withExtension: "png", subdirectory: "PTACaptcha"))
        let piece = try #require(Bundle.module.url(forResource: "piece", withExtension: "png", subdirectory: "PTACaptcha"))
        let challenge = try SliderCaptcha(bigImage: Data(contentsOf: background).base64EncodedString(),
            smallImage: Data(contentsOf: piece).base64EncodedString(), tagWidth: 120, yHeight: 218)
        let result = try PTAEdgeCaptchaSolver().solve(challenge, canvasLength: 340)
        #expect(abs(result.pixelOffset - 287) <= 2)
    }
    @Test func independentLogin() throws {
        let phone = try PTAClient.Login(account: "13000000000", password: "sample", rememberMe: true)
        #expect(phone.phone == "+8613000000000" && phone.email == nil)
        let email = try PTAClient.Login(account: "test@example.org", password: "sample", rememberMe: true)
        #expect(email.email == "test@example.org" && email.phone == nil)
        var verified = email
        verified.ticket = "test-ticket"
        verified.randStr = "test-random"
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(verified)) as? [String: Any])
        #expect(json["ticket"] as? String == "test-ticket")
        #expect(json["randStr"] as? String == "test-random")
        #expect(throws: PTAError.self) {
            try PTAClient.Login(account: "12345678", password: "sample", rememberMe: true)
        }
    }
}

@Test func malformedPTAErrorCannotBecomeSuccessfulLogin() throws {
    for (body, code) in CompatibilitySamples.malformedErrorEnvelopes {
        #expect {
            try PTAClient.responseErrorCode(Data(body.utf8), status: 200, operation: .ptaLogin)
        } throws: { ($0 as? WUSTFailure)?.code == code }
    }
    #expect(try PTAClient.responseErrorCode(Data("{}".utf8), status: 200, operation: .ptaTasks) == nil)
    let captcha = Data(#"{"error":{"code":"GATEWAY_WRONG_CAPTCHA"}}"#.utf8)
    #expect(try PTAClient.responseErrorCode(captcha, status: 400, operation: .ptaLogin) == "GATEWAY_WRONG_CAPTCHA")
}
