import Foundation
import Testing
@testable import WUSTFoundation

struct AuthServerCredentialErrorTests {
    private let loginURL = URL(string: "https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F")!
    private let service = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
    private func page(_ error: String) -> Data {
        Data("<form id='pwdFromId'><span id='showErrorTip'>\(error)</span></form>".utf8)
    }
    private func response(_ url: URL, status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    @Test(arguments: ["用户名或密码错误", "账号或密码错误，请重新输入。", "密码错误！", "Invalid username or password."])
    func explicitRejectionHasItsOwnErrorType(_ message: String) {
        #expect(throws: AuthServerCredentialError.invalidCredentials) {
            try AuthServerPasswordResponse.validate(data: page(message), response: response(loginURL), loginURL: loginURL, service: service)
        }
    }

    @Test(arguments: ["验证码错误", "账号已锁定", "密码错误次数过多，账号已锁定", "密码错误，账号已锁定", "请完成二次认证", "密码已过期", "登录未完成", "注意：用户名或密码错误会导致锁定"])
    func otherFailuresAreNotMislabelledAsBadPassword(_ message: String) {
        #expect(throws: AuthServerLoginError.loginNotCompleted) {
            try AuthServerPasswordResponse.validate(data: page(message), response: response(loginURL), loginURL: loginURL, service: service)
        }
    }

    @Test func placeholderScriptsAndHiddenTextDoNotCountAsARejection() throws {
        let html = """
        <form id='pwdFromId'><input placeholder='用户名或密码错误'>
        <span id='showErrorTip'></span><p>用户名或密码错误</p>
        <script>var unused = '用户名或密码错误';</script>
        <span id='msg' hidden>用户名或密码错误</span></form>
        """
        #expect(try !AuthServerPasswordResponse.explicitlyRejectsCredentials(html))
        #expect(try !AuthServerPasswordResponse.explicitlyRejectsCredentials("<form id='pwdFromId'><span id='showErrorTip'>密码错误</span><div role='alert'>账号已锁定</div></form>"))
    }

    @Test func HTTPAndOriginFailuresKeepTheirOwnMeaning() throws {
        #expect(throws: AuthServerLoginError.unexpectedStatusCode(503)) {
            try AuthServerPasswordResponse.validate(data: page("密码错误"), response: response(loginURL, status: 503), loginURL: loginURL, service: service)
        }
        #expect(throws: AuthServerLoginError.loginNotCompleted) {
            try AuthServerPasswordResponse.validate(data: page("密码错误"), response: response(URL(string: "https://other.invalid/")!), loginURL: loginURL, service: service)
        }
        try AuthServerPasswordResponse.validate(data: page("密码错误"), response: response(service), loginURL: loginURL, service: service)
    }
}

/// A refused ticket is not a missing cookie: the authentication step succeeded, but the teaching
/// system answered with its anonymous landing page instead of establishing a session.
struct AuthServerRefusedTicketTests {
    private let loginURL = URL(string: "https://auth.wust.edu.cn/authserver/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F")!
    private let service = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
    private func response(_ url: URL, status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
    /// The exact body the live server returns when it does not honour the ticket.
    private let landing = Data("""
    <script languge='javascript'>window.location.href='https://auth.wust.edu.cn/lyuapServer/login?service=https%3A%2F%2Fbkjx.wust.edu.cn%2Fjsxsd%2F'</script>
    """.utf8)

    @Test func anonymousLandingPageIsNotReportedAsSuccess() {
        #expect {
            try AuthServerPasswordResponse.validate(data: landing, response: response(service), loginURL: loginURL, service: service)
        } throws: { error in
            error as? AuthServerLoginError == .teachingSessionNotEstablished
        }
    }

    @Test func locationReplaceToAuthenticationHostAlsoCounts() {
        let html = Data("<html><script>location.replace('https://auth.wust.edu.cn/lyuapServer/login')</script></html>".utf8)
        #expect(AuthServerPasswordResponse.rejectsTicket(html: html, relativeTo: service))
    }

    @Test(arguments: [
        // A normal teaching page that navigates within the teaching host is a real login.
        "<html><script>location.href='/jsxsd/framework/xsMain_old.jsp'</script></html>",
        // Plain scripts never count.
        "<html><script>var a = 1;</script></html>",
        // A non-TLS or foreign target is not the school's authentication host.
        "<html><script>location.href='http://auth.wust.edu.cn/x'</script></html>",
        "<html><script>location.href='https://evil.example/x'</script></html>",
    ])
    func genuineTeachingPagesAreNotRejected(_ html: String) {
        #expect(!AuthServerPasswordResponse.rejectsTicket(html: Data(html.utf8), relativeTo: service))
    }
}
