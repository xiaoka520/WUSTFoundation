import Foundation
import ImageIO
import SwiftSoup

public enum PersonalCenterError: Error, Equatable, Sendable, LocalizedError {
    case authenticationRequired
    case unavailable
    case invalidScene
    case responseTooLarge
    case invalidImage
    case unexpectedStatusCode(Int)
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: "请先登录学校个人中心。"
        case .unavailable: "个人中心没有可用的身份码场景或入口。"
        case .invalidScene: "身份码使用场景无效。"
        case .responseTooLarge: "个人中心响应超过大小限制。"
        case .invalidImage: "身份码图片无效。"
        case .unexpectedStatusCode(let status): "个人中心请求失败（HTTP \(status)）。"
        case .rejected: "个人中心拒绝了请求。"
        }
    }
}

public struct IdentityQRCode: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let imageData: Data
    public let sceneID: String
    public let sceneName: String
    public let fetchedAt: Date
    public let expiresAt: Date
    public var description: String { "IdentityQRCode" }
    public var debugDescription: String { description }
}

public struct PersonalCenterService: Sendable {
    static let page = URL(string: "https://auth.wust.edu.cn/personalInfo/personalMobile/index.html")!
    private static let profile = URL(string: "https://auth.wust.edu.cn/personalInfo/personalInfo/mobile/queryPersonalInfo")!
    private static let photo = URL(string: "https://auth.wust.edu.cn/authserver/identityQrCode/getExIdentityQrCodePhoto.htl")!
    private static let maximumResponseBytes = 12 * 1024 * 1024
    public init() {}

    public func fetchNickname(using session: URLSession) async throws -> String? {
        do { return try await fetchNicknameCore(using: session) }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchNicknameCore(using session: URLSession) async throws -> String? {
        try await profile(using: session).nickname
    }

    public func fetchIdentityQRCode(sceneID: String? = nil, using session: URLSession) async throws -> IdentityQRCode {
        do { return try await fetchIdentityQRCodeCore(sceneID: sceneID, using: session) }
        catch { throw WUSTOperation.identityCode.outward(error) }
    }

    func fetchIdentityQRCodeCore(sceneID: String? = nil, using session: URLSession) async throws -> IdentityQRCode {
        let preparation = try await prepareCode(sceneID: sceneID, using: session)
        return try await issueCode(preparation, using: session)
    }

    struct CodePreparation: Sendable {
        let page: URL
        let scene: Scene
    }

    func prepareCode(sceneID: String?, using session: URLSession) async throws -> CodePreparation {
        let fields = try await profile(using: session)
        return try await prepareCode(sceneID: sceneID, fields: fields, using: session)
    }

    func prepareCode(sceneID: String?, fields: Profile, using session: URLSession) async throws -> CodePreparation {
        guard let raw = fields.identityQrCodeH5Url, !raw.isEmpty else { throw PersonalCenterError.unavailable }
        guard let page = URL(string: raw, relativeTo: Self.page)?.absoluteURL,
              Self.allowed(page), page.path == "/authserver/identityQrCode/getExIdentityQrCode.do" else {
            throw WUSTOperation.identityCode.issue(.redirect, "identityQrCodeH5Url")
        }
        let htmlData = try await load(page, referer: Self.page, using: session)
        guard let html = String(data: htmlData, encoding: .utf8) else { throw WUSTOperation.identityCode.issue(.format, "page") }
        let scenes = try Self.scenes(from: html)
        guard let scene = sceneID == nil ? scenes.first : scenes.first(where: { $0.wid == sceneID }) else {
            throw sceneID == nil ? PersonalCenterError.unavailable : PersonalCenterError.invalidScene
        }
        return CodePreparation(page: page, scene: scene)
    }

    func issueCode(_ preparation: CodePreparation, using session: URLSession) async throws -> IdentityQRCode {
        try Task.checkCancellation()
        let started = Date()
        let data = try await load(Self.photo, referer: preparation.page, sceneID: preparation.scene.wid, using: session)
        return try Self.qrCode(from: data, scene: preparation.scene, started: started, received: Date())
    }

    private struct EntryResponse: Decodable { let code: String }

    func profile(using session: URLSession, includeAvatar: Bool = false) async throws -> Profile {
        let landing = try await load(Self.page, referer: Self.page, using: session)
        if ParsingDiagnostics.shape(landing) == .json {
            let result = try WUSTOperation.personalProfile.decode(EntryResponse.self, from: landing)
            try Self.check(result.code)
        }
        let data = try await load(Self.profile, referer: Self.page, using: session)
        let result = try WUSTOperation.personalProfile.decode(ProfileResponse.self, from: data)
        try Self.check(result.code)
        guard var fields = result.data else { throw WUSTOperation.personalProfile.issue(.missing, "data") }
        if !includeAvatar { fields.headImageIcon = nil }
        return fields
    }

    private func load(_ url: URL, referer: URL, sceneID: String? = nil, using session: URLSession) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        // Navigate normally so CAS can redirect back and establish the site session.
        if url != Self.page {
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        if let token = session.configuration.httpCookieStorage?.cookies(for: url)?.first(where: { $0.name == "REFERERCE_TOKEN" })?.value {
            request.setValue(token, forHTTPHeaderField: "refererToken")
        }
        if let sceneID {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            var form = URLComponents()
            form.queryItems = [URLQueryItem(name: "sceneWid", value: sceneID)]
            request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        }
        do {
            let (data, response) = try await HTTPTransport().bounded(
                request, limit: Self.maximumResponseBytes, using: session, delegate: PersonalCenterRedirectPolicy()
            ) { response in
                guard let http = response as? HTTPURLResponse, let final = http.url else { throw WUSTOperation.personalProfile.issue(.unexpectedContent, "http") }
                guard Self.allowed(final) else { throw WUSTOperation.personalProfile.issue(.redirect, "host") }
                if http.statusCode == 401 {
                    throw PersonalCenterError.authenticationRequired
                }
                guard http.statusCode == 200 else { throw PersonalCenterError.unexpectedStatusCode(http.statusCode) }
                guard final.path == url.path || final.path == "/authserver/login" else { throw WUSTOperation.personalProfile.issue(.redirect, "path") }
            }
            try Task.checkCancellation()
            try ParsingDiagnostics.inspectPage(data)
            if response.url?.path == "/authserver/login" {
                guard case .form = try AuthServerNavigation.loginPage(in: data) else { throw WUSTOperation.personalProfile.issue(.unexpectedContent, "loginPage") }
                throw PersonalCenterError.authenticationRequired
            }
            return data
        } catch HTTPError.responseTooLarge {
            throw PersonalCenterError.responseTooLarge
        }
    }

    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "auth.wust.edu.cn" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
    }

    static func check(_ code: String) throws {
        if code == "2106040302" { throw PersonalCenterError.authenticationRequired }
        guard code == "0" else { throw PersonalCenterError.rejected(code) }
    }

    struct Scene: Decodable { let wid: String; let sceneName: String }
    static func scenes(from html: String) throws -> [Scene] {
        let document = try SwiftSoup.parse(html)
        let pattern = #"\btabList\s*:\s*(?:'([^']*)'|"((?:\\.|[^"\\])*)")"#
        let regex = try NSRegularExpression(pattern: pattern)
        for script in try document.select("script") {
            let source = script.data()
            guard let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) else { continue }
            let group = match.range(at: 1).location == NSNotFound ? 2 : 1
            guard let range = Range(match.range(at: group), in: source) else { continue }
            let text = String(source[range]).replacingOccurrences(of: "&quot;", with: "\"")
            let scenes = try WUSTOperation.personalProfile.decode([Scene].self, from: Data(text.utf8))
            guard scenes.allSatisfy({ !$0.wid.isEmpty }) else { throw WUSTOperation.identityCode.issue(.format, "tabList.wid") }
            return scenes
        }
        throw WUSTOperation.identityCode.issue(.missing, "tabList")
    }

    static func qrCode(from data: Data, scene: Scene, started: Date, received: Date) throws -> IdentityQRCode {
        let response = try WUSTOperation.personalProfile.decode(QRResponse.self, from: data)
        try check(response.errcode)
        guard let lifetime = response.validTime, lifetime.isFinite, lifetime > 0 else { throw WUSTOperation.identityCode.issue(.inconsistent, "validTime") }
        guard let encoded = response.qrCodeImageBase64, encoded.utf8.count <= 12 * 1024 * 1024,
              encoded.hasPrefix("data:image/"), let comma = encoded.firstIndex(of: ","),
              encoded[..<comma].hasSuffix(";base64"), let image = Data(base64Encoded: String(encoded[encoded.index(after: comma)...])),
              image.count <= 8 * 1024 * 1024, let source = CGImageSourceCreateWithData(image as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw PersonalCenterError.invalidImage }
        let expires = started.addingTimeInterval(lifetime)
        guard expires > received else { throw WUSTOperation.identityCode.issue(.inconsistent, "expiresAt") }
        return IdentityQRCode(imageData: image, sceneID: scene.wid, sceneName: scene.sceneName, fetchedAt: received, expiresAt: expires)
    }

    private struct ProfileResponse: Decodable { let code: String; let data: Profile? }
    struct Profile: Decodable, Sendable {
        struct AccountSetting: Decodable, Sendable {
            let userid: String?
        }
        // An optional image must not make account verification fail.
        private enum CodingKeys: String, CodingKey { case headImageIcon, accountSetting, nickName, identityQrCodeH5Url }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            do { headImageIcon = try fields.decodeIfPresent(String.self, forKey: .headImageIcon) }
            catch {
                ParsingDiagnostics.recordFallback(error)
                headImageIcon = nil
            }
            accountSetting = try fields.decodeIfPresent(AccountSetting.self, forKey: .accountSetting)
            nickName = try fields.decodeIfPresent(String.self, forKey: .nickName)
            identityQrCodeH5Url = try fields.decodeIfPresent(String.self, forKey: .identityQrCodeH5Url)
        }

        var headImageIcon: String?
        var avatarData: Data?
        let accountSetting: AccountSetting?
        let nickName: String?
        let identityQrCodeH5Url: String?

        var nickname: String? {
            let name = nickName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return name?.isEmpty == false ? name : nil
        }
    }
    private struct QRResponse: Decodable {
        let errcode: String
        let validTime: Double?
        let qrCodeImageBase64: String?
        private enum CodingKeys: String, CodingKey { case errcode, validTime, qrCodeImageBase64 }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            errcode = try c.decode(String.self, forKey: .errcode)
            if errcode != "0" { validTime = nil; qrCodeImageBase64 = nil; return }
            do { validTime = try c.decode(Double.self, forKey: .validTime) }
            catch DecodingError.typeMismatch {
                let text = try c.decode(String.self, forKey: .validTime)
                guard let number = Double(text) else {
                    throw DecodingError.dataCorruptedError(forKey: .validTime, in: c, debugDescription: "Invalid lifetime")
                }
                validTime = number
            }
            qrCodeImageBase64 = try c.decodeIfPresent(String.self, forKey: .qrCodeImageBase64)
        }
    }
}

private final class PersonalCenterRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(PersonalCenterService.allowed) == true && request.httpMethod == "GET" ? request : nil)
    }
}
