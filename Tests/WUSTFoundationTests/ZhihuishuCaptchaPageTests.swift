#if canImport(WebKit) && canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import Testing
@testable import WUSTFoundation

@MainActor
struct ZhihuishuCaptchaPageTests {
    @Test func officialCallbackReturnsOneOpaqueResultWithoutAccountOrPassword() throws {
        let nonce = UUID().uuidString
        let html = ZhihuishuCaptchaPage.html(nonce: nonce)
        #expect(!html.contains("type=password"))
        #expect(!html.contains("/zhsuser/login/code"))
        let script = try #require(html.components(separatedBy: "<script>").last?.components(separatedBy: "</script>").first)
        let context = try #require(JSContext())
        context.evaluateScript("var window=this,messages=[],options; window.webkit={messageHandlers:{wustZhihuishuCaptcha:{postMessage:x=>messages.push(x)}}}; function AbleCaptcha(value){options=value;}")
        context.evaluateScript(script)
        #expect(context.exception == nil)
        #expect(context.evaluateScript("messages.length")?.toInt32() == 0)
        context.evaluateScript("options.onSuccessAble(null,null,{data:{}}); options.onSuccessAble(null,null,{data:{validate:''}});")
        #expect(context.evaluateScript("messages.length")?.toInt32() == 0)
        context.evaluateScript("options.onSuccessAble(null,null,{data:{validate:'synthetic-provider-token'}}); options.onSuccessAble(null,null,{data:{validate:'synthetic-replay'}});")
        #expect(context.evaluateScript("messages.length")?.toInt32() == 1)
        #expect(context.evaluateScript("messages[0].nonce")?.toString() == nonce)
        #expect(context.evaluateScript("messages[0].validation")?.toString() == "synthetic-provider-token")
        #expect(context.exception == nil)
    }
}
#endif
