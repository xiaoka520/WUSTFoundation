import Foundation
import Testing
@testable import WUSTFoundation

struct AuthServerNavigationTests {
    private let service = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
    private let login = URL(string: "https://auth.wust.edu.cn/authserver/login")!

    @Test(arguments: [
        "var locationUrl='https://atrust.wust.edu.cn/controller/v1/public/verify?ticket=SYNTHETIC_SECRET';window.location.href=locationUrl;",
        "const dest = 'https://atrust.wust.edu.cn/controller/v1/public/verify?sign=SYNTHETIC_SECRET';\nlocation.replace(dest);",
        "location.href='https://atrust.wust.edu.cn/controller/v1/public/verify?token=SYNTHETIC_SECRET';"
    ])
    func staticGatewayNavigationIsClassifiedWithoutExposingTickets(_ script: String) throws {
        let data = Data("<script>\(script)</script>".utf8)
        let target = try #require(AuthServerNavigation.targets(in: data, relativeTo: service).first)
        #expect(target.host == "atrust.wust.edu.cn")
        #expect(target.path == "/controller/v1/public/verify")
        #expect(!String(reflecting: target).contains("SYNTHETIC_SECRET"))
        let response = HTTPURLResponse(url: service, statusCode: 200, httpVersion: nil, headerFields: nil)!
        #expect(throws: AuthServerLoginError.gatewayVerificationRequired) {
            try AuthServerPasswordResponse.validate(data: data, response: response, loginURL: login, service: service)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, response: response, body: data) { event in
            #expect(event.scriptNavigationHost == "atrust.wust.edu.cn")
            #expect(event.scriptNavigationPath == "/controller/v1/public/verify")
            #expect(event.bodyPreview == nil)
            #expect(!String(reflecting: event).contains("SYNTHETIC_SECRET"))
            #expect(!String(reflecting: event).contains("ticket="))
        }
    }

    @Test(arguments: [
        #"var text=";location.href='https://atrust.wust.edu.cn/controller/v1/public/verify';";"#,
        "// location.href='https://atrust.wust.edu.cn/controller/v1/public/verify';",
        "/* location.href='https://atrust.wust.edu.cn/controller/v1/public/verify'; */",
        "var u='https://atrust.wust.edu.cn/controller/v1/public/verify'; u='https://other.invalid/'; location.href=u;",
        "var u='https://atrust.wust.edu.cn/controller/v1/public/verify' + suffix; location.href=u;",
        "location.href='http://atrust.wust.edu.cn/controller/v1/public/verify';",
        "location.href='https://atrust.wust.edu.cn.evil.invalid/controller/v1/public/verify';",
        "location.href='https://secret@atrust.wust.edu.cn/controller/v1/public/verify';",
        "location.href='https://atrust.wust.edu.cn:444/controller/v1/public/verify';",
        "location.href=calculateURL('SYNTHETIC_SECRET');"
    ])
    func ambiguousOrUntrustedScriptsHaveNoRecognizedTarget(_ script: String) {
        let data = Data("<script>\(script)</script>".utf8)
        #expect(AuthServerNavigation.targets(in: data, relativeTo: service).isEmpty)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        LoginSessionDiagnostic.record(.authenticationResponse, using: session, url: service, body: data) { event in
            #expect(event.scriptNavigationHost == nil)
            #expect(event.bodyPreview == nil)
            #expect(!String(reflecting: event).contains("SYNTHETIC_SECRET"))
        }
    }

    @Test func SMSUsesTheSameGatewayClassification() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GatewayLandingProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let context = AuthServerSMSLoginContext(resendAfterSeconds: nil, loginURL: login,
                                               service: service, fields: [:])
        await #expect(throws: AuthServerLoginError.gatewayVerificationRequired) {
            try await AuthServerSMSLoginService().login(code: "123456", context: context, using: session)
        }
    }

    @Test func knownTargetDoesNotMakeEveryScriptAGatewayChallenge() throws {
        for script in ["location.href='/jsxsd/framework/xsMain_old.jsp';",
                       "location.href='https://atrust.wust.edu.cn/other';"] {
            let data = Data("<script>\(script)</script>".utf8)
            try AuthServerNavigation.checkServiceLanding(data: data, url: service)
        }
        #expect(throws: AuthServerLoginError.gatewayVerificationRequired) {
            try AuthServerNavigation.checkGateway(data: Data(), url: URL(string: "https://atrust.wust.edu.cn/controller/v1/public/verify?secret=SYNTHETIC_SECRET"))
        }
    }
}

private final class GatewayLandingProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let response = HTTPURLResponse(url: URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!,
                                       statusCode: 200, httpVersion: nil, headerFields: nil)!
        let body = Data("<script>var locationUrl='https://atrust.wust.edu.cn/controller/v1/public/verify?ticket=SYNTHETIC_SECRET';window.location.href=locationUrl;</script>".utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
