import Foundation
import ImageIO

/// 头像请求、身份校验或图像内容错误。
public enum StudentAvatarError: Error, Equatable, Sendable, LocalizedError {
    /// 读取头像需要有效的登录会话。
    case authenticationRequired
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 服务拒绝请求，关联值保留返回的拒绝信息，禁止直接记录。
    case rejected(String)
    /// 头像图片超过大小限制。
    case imageTooLarge
    /// 无法识别头像图片格式。
    case invalidImage

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: "读取头像需要有效的登录会话。"
        case .unexpectedStatusCode(let status): "头像请求失败（HTTP \(status)）。"
        case .rejected: "头像服务拒绝了请求。"
        case .imageTooLarge: "头像图片超过大小限制。"
        case .invalidImage: "无法识别头像图片格式。"
        }
    }
}

/// 获取当前会话对应的学生头像。
public struct StudentAvatarService: Sendable {
    private static let pageURL = URL(string: "https://auth.wust.edu.cn/personalInfo/personCenter/index.html")!
    private static let maximumImageBytes = 8 * 1024 * 1024
    private static let maximumResponseBytes = 12 * 1024 * 1024

    /// 创建读取当前账号头像的服务。
    public init() {}

    /// 读取当前账号头像。未提供头像时返回 nil，响应错误应单独处理。
    public func fetchAvatar(using session: URLSession) async throws -> Data? {
        do { return try await fetchAvatarCore(using: session) }
        catch { throw WUSTOperation.personalProfile.outward(error) }
    }

    func fetchAvatarCore(using session: URLSession) async throws -> Data? {
        var components = URLComponents(string: "https://auth.wust.edu.cn/personalInfo/UserData/user/queryUserData")!
        components.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]
        let url = components.url!
        if session.configuration.httpCookieStorage?.cookies(for: url)?.contains(where: {
            $0.name == "REFERERCE_TOKEN" && !$0.value.isEmpty
        }) != true {
            var pageRequest = URLRequest(url: Self.pageURL)
            pageRequest.cachePolicy = .reloadIgnoringLocalCacheData
            pageRequest.timeoutInterval = 30
            _ = try await load(pageRequest, using: session)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.pageURL.absoluteString, forHTTPHeaderField: "Referer")
        if let token = session.configuration.httpCookieStorage?.cookies(for: url)?
            .first(where: { $0.name == "REFERERCE_TOKEN" })?.value {
            request.setValue(token, forHTTPHeaderField: "refererToken")
        }
        let data = try await load(request, requiresJSON: true, using: session)
        return try Self.avatar(from: data)
    }

    private func load(_ request: URLRequest, requiresJSON: Bool = false, using session: URLSession) async throws -> Data {
        do {
            let (data, response) = try await HTTPTransport().bounded(
                request, limit: Self.maximumResponseBytes, using: session, delegate: AvatarRedirectPolicy()
            ) { response in
                let http = try Self.response(response)
                if http.url?.path == "/authserver/login" { return }
                guard http.url?.path == request.url?.path else { throw WUSTOperation.personalProfile.issue(.redirect, "path") }
                if requiresJSON, http.mimeType?.lowercased() != "application/json" {
                    throw WUSTOperation.personalProfile.issue(.unexpectedContent, "contentType")
                }
            }
            try Task.checkCancellation()
            if response.url?.path == "/authserver/login" {
                _ = try AuthServerNavigation.loginPage(in: data)
                throw StudentAvatarError.authenticationRequired
            }
            return data
        } catch HTTPError.responseTooLarge {
            throw StudentAvatarError.imageTooLarge
        }
    }

    static func avatar(from response: Data) throws -> Data? {
        let result = try JSONDecoder().decode(AvatarResponse.self, from: response)
        if result.code == "2106040302" { throw StudentAvatarError.authenticationRequired }
        guard result.code == "0" else { throw StudentAvatarError.rejected(result.code) }
        guard let fields = result.datas else { throw WUSTOperation.personalProfile.issue(.missing, "datas") }
        return try decodeImage(fields.headImageIcon)
    }

    static func optionalImage(_ value: String?) -> Data? {
        do { return try decodeImage(value) }
        catch {
            ParsingDiagnostics.recordFallback(error)
            return nil
        }
    }

    static func decodeImage(_ value: String?) throws -> Data? {
        guard var encoded = value, !encoded.isEmpty else { return nil }
        if encoded.hasPrefix("data:") {
            guard let comma = encoded.firstIndex(of: ","),
                  encoded[..<comma].hasPrefix("data:image/"),
                  encoded[..<comma].hasSuffix(";base64") else { throw StudentAvatarError.invalidImage }
            encoded = String(encoded[encoded.index(after: comma)...])
        }
        guard encoded.utf8.count <= ((maximumImageBytes + 2) / 3) * 4 else {
            throw StudentAvatarError.imageTooLarge
        }
        guard let data = Data(base64Encoded: encoded),
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0 else { throw StudentAvatarError.invalidImage }
        guard data.count <= maximumImageBytes else { throw StudentAvatarError.imageTooLarge }
        return data
    }

    private static func response(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            throw WUSTOperation.personalProfile.issue(.unexpectedContent, "http")
        }
        guard PersonalCenterService.allowed(url) else { throw WUSTOperation.personalProfile.issue(.redirect, "host") }
        if http.statusCode == 401 {
            throw StudentAvatarError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw StudentAvatarError.unexpectedStatusCode(http.statusCode) }
        return http
    }
}

private struct AvatarResponse: Decodable {
    let code: String
    let datas: AvatarFields?
}

private struct AvatarFields: Decodable {
    let headImageIcon: String?
}

private final class AvatarRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let url = request.url
        let allowed = url?.scheme == "https" && url?.host == "auth.wust.edu.cn"
            && (url?.port == nil || url?.port == 443)
        completionHandler(allowed ? request : nil)
    }
}
