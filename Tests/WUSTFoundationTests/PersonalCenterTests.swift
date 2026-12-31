import Foundation
import Testing
@testable import WUSTFoundation

struct PersonalCenterTests {
    @Test func sceneConfigurationIsReadWithoutExecutingScripts() throws {
        let html = "<script>var app={tabList:'[{&quot;wid&quot;:&quot;synthetic&quot;,&quot;sceneName&quot;:&quot;通行&quot;}]'}</script>"
        let scenes = try PersonalCenterService.scenes(from: html)
        #expect(scenes.first?.wid == "synthetic")
        #expect(scenes.first?.sceneName == "通行")
        #expect { try PersonalCenterService.scenes(from: "<html>login</html>") } throws: { ($0 as? WUSTFailure)?.code == .missing }
    }
    @Test func authenticationAndOtherBusinessFailuresAreDistinct() {
        #expect(throws: PersonalCenterError.authenticationRequired) { try PersonalCenterService.check("2106040302") }
        #expect(throws: PersonalCenterError.rejected("unavailable")) { try PersonalCenterService.check("unavailable") }
        #expect(!PersonalCenterService.allowed(URL(string: "https://other.invalid/")!))
    }
    @Test func QRResponseRejectsExpiredOrInvalidImages() {
        let scene = PersonalCenterService.Scene(wid: "test", sceneName: "通行")
        let start = Date()
        #expect(throws: PersonalCenterError.invalidImage) {
            try PersonalCenterService.qrCode(from: Data(#"{"errcode":"0","validTime":15,"qrCodeImageBase64":"invalid"}"#.utf8), scene: scene, started: start, received: start)
        }
        let image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
        let data = Data((#"{"errcode":"0","validTime":"15","qrCodeImageBase64":""# + image + #""}"#).utf8)
        #expect {
            try PersonalCenterService.qrCode(from: data, scene: scene, started: start, received: start.addingTimeInterval(16))
        } throws: { ($0 as? WUSTFailure)?.code == .inconsistent }
    }
}
