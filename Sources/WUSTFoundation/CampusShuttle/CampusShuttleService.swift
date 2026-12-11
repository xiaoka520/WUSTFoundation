import CryptoKit
import Foundation

struct CampusShuttleService: Sendable {
    private static let cardPath = "api/upp/contentDisplay/queryAppointCard/e05973ba27214e7a97234733848f05d5"

    func fetchSchedule(using session: URLSession) async throws -> CampusShuttleSchedule {
        do {
            return try await fetchSchedule(from: .primary, using: session)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            return try await fetchSchedule(from: .backup, using: session)
        }
    }

    private func fetchSchedule(from portal: CampusShuttlePortal, using session: URLSession) async throws -> CampusShuttleSchedule {
        do { return try await readSchedule(from: portal, using: session) }
        catch CampusShuttleError.authenticationRequired {
            try Task.checkCancellation()
            try await establishPortalSession(for: portal, using: session)
            return try await readSchedule(from: portal, using: session)
        }
    }

    private func establishPortalSession(for portal: CampusShuttlePortal, using session: URLSession) async throws {
        var components = URLComponents(url: portal.baseURL.appendingPathComponent("auth"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "service", value: portal.scheduleURL.absoluteString)]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 30
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (_, response) = try await session.data(for: request, delegate: PortalSSORedirectDelegate(portal: portal))
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw CampusShuttleError.invalidResponse }
        if http.statusCode == 401 || (300..<400).contains(http.statusCode) ||
            ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host ?? "") {
            throw CampusShuttleError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw CampusShuttleError.unexpectedStatusCode(http.statusCode) }
        guard portal.contains(url) else { throw CampusShuttleError.invalidResponse }
        // The profile and card JSON, rather than this HTML response, validate the portal session.
    }

    private func readSchedule(from portal: CampusShuttlePortal, using session: URLSession) async throws -> CampusShuttleSchedule {
        var login = makeRequest(path: "tryLoginUserInfo", method: "POST", portal: portal, using: session)
        login.setValue("ly-upp", forHTTPHeaderField: "gatewayAppId")
        login.setValue("application/x-www-form-urlencoded;charset=utf-8", forHTTPHeaderField: "Content-Type")
        login.setValue(portal.origin, forHTTPHeaderField: "Origin")
        let token = session.configuration.httpCookieStorage?.cookies(for: portal.baseURL)?
            .first(where: { $0.name == "tokenId" }).map { $0.value.removingPercentEncoding ?? $0.value }
        login.setValue(token ?? "undefined", forHTTPHeaderField: "Authorization")
        let profile: PortalProfile = try await fetch(login, from: portal, using: session)
        let cardToken: String? = switch portal {
        case .primary: profile.accessToken ?? "null"
        case .backup: [profile.tokenID, token].compactMap { $0 }.first { !$0.isEmpty }
        }
        guard !profile.userID.value.isEmpty, let cardToken else {
            throw CampusShuttleError.authenticationRequired
        }

        var request = makeRequest(path: Self.cardPath, method: "GET", portal: portal, using: session)
        request.setValue(cardToken, forHTTPHeaderField: "Authorization")
        request.setValue(profile.userID.value, forHTTPHeaderField: "loginUserId")
        request.setValue(profile.userID.value, forHTTPHeaderField: "loginUserName")
        request.setValue(profile.orgID?.value, forHTTPHeaderField: "loginUserOrgId")
        if portal == .primary {
            request.setValue(profile.departmentID?.value, forHTTPHeaderField: "loginUserDeptId")
        }

        let card: PortalCard = try await fetch(request, from: portal, using: session)
        return try CampusShuttleParser().parse(card.contentDisplay.html)
    }

    private func makeRequest(path: String, method: String, portal: CampusShuttlePortal, using session: URLSession) -> URLRequest {
        var components = URLComponents(
            url: portal.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false
        )!
        let now = Date().timeIntervalSince1970
        if method == "GET" {
            components.queryItems = [URLQueryItem(name: "_t", value: String(Int64(now)))]
        }
        let timestamp = String(Int64(now * 1000))
        let signature = Insecure.MD5.hash(data: Data("timestamp=\(timestamp),key=lianyi2019".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let url = components.url!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(portal.baseURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue(timestamp, forHTTPHeaderField: "csrfTimestamp")
        request.setValue(signature, forHTTPHeaderField: "csrfToken")
        if let cookie = session.configuration.httpCookieStorage?.cookies(for: url)?
            .first(where: { $0.name == "XSRF-TOKEN" }) {
            request.setValue(cookie.value.removingPercentEncoding ?? cookie.value, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
        return request
    }

    private func fetch<Value: Decodable>(_ request: URLRequest, from portal: CampusShuttlePortal, using session: URLSession) async throws -> Value {
        let (data, response) = try await session.data(for: request, delegate: CampusShuttleRedirectDelegate())
        guard let http = response as? HTTPURLResponse, let url = http.url,
              portal.contains(url) else { throw CampusShuttleError.invalidResponse }
        if http.statusCode == 401 || (300..<400).contains(http.statusCode) {
            throw CampusShuttleError.authenticationRequired
        }
        guard http.statusCode == 200 else {
            throw CampusShuttleError.unexpectedStatusCode(http.statusCode)
        }
        if http.mimeType == "text/html" { throw CampusShuttleError.authenticationRequired }
        guard let envelope = try? JSONDecoder().decode(PortalResponse<Value>.self, from: data) else {
            throw CampusShuttleError.invalidResponse
        }
        if [302, 401].contains(envelope.meta.statusCode) { throw CampusShuttleError.authenticationRequired }
        guard envelope.meta.success else { throw CampusShuttleError.rejected(envelope.meta.statusCode) }
        guard let value = envelope.data else { throw CampusShuttleError.invalidResponse }
        return value
    }

}

final class PortalSSORedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let portal: CampusShuttlePortal

    init(portal: CampusShuttlePortal) { self.portal = portal }

    func permits(_ request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil,
              portal.contains(url) || ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host ?? ""),
              request.httpMethod == "GET" || request.httpMethod == "HEAD",
              request.httpBody == nil, request.httpBodyStream == nil else { return false }
        return true
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(permits(request) ? request : nil)
    }
}

private final class CampusShuttleRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct PortalResponse<Value: Decodable>: Decodable {
    struct Metadata: Decodable {
        let success: Bool
        let statusCode: Int
    }

    let meta: Metadata
    let data: Value?

    private enum CodingKeys: String, CodingKey { case meta, data }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meta = try container.decode(Metadata.self, forKey: .meta)
        data = meta.success ? try container.decodeIfPresent(Value.self, forKey: .data) : nil
    }
}

private struct PortalProfile: Decodable {
    let accessToken: String?
    let tokenID: String?
    let userID: PortalID
    let orgID: PortalID?
    let departmentID: PortalID?

    private enum CodingKeys: String, CodingKey {
        case accessToken
        case tokenID = "tokenId"
        case userID = "userId"
        case orgID = "orgId"
        case departmentID = "departmentId"
    }
}

private struct PortalID: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else {
            value = try String(container.decode(Int64.self))
        }
    }
}

private struct PortalCard: Decodable {
    struct ContentDisplay: Decodable {
        let html: String
    }

    let contentDisplay: ContentDisplay
}
