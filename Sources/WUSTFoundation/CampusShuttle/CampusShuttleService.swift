import CryptoKit
import Foundation

struct CampusShuttleService: Sendable {
    private static let cardPath = "api/upp/contentDisplay/queryAppointCard/e05973ba27214e7a97234733848f05d5"

    var diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil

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
            let landing = try await establishPortalSession(for: portal, using: session)
            return try await readSchedule(from: portal, using: session, landing: landing)
        }
    }

    private func establishPortalSession(for portal: CampusShuttlePortal, using session: URLSession) async throws -> PortalLanding {
        var components = URLComponents(url: portal.baseURL.appendingPathComponent("auth"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "service", value: portal.scheduleURL.absoluteString)]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 30
        AuthServerRequestHeaders.apply(to: &request, ajax: false)
        let delegate = PortalSSORedirectDelegate(portal: portal)
        let (_, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session, delegate: delegate)
        LoginSessionDiagnostic.record(.shuttlePortalSSOResponse, using: session, response: response, diagnostics: diagnostics)
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw WUSTOperation.shuttle.issue(.unexpectedContent, "http") }
        if http.statusCode == 401 || (300..<400).contains(http.statusCode) ||
            ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host ?? "") {
            throw CampusShuttleError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw CampusShuttleError.unexpectedStatusCode(http.statusCode) }
        guard portal.contains(url) else { throw WUSTOperation.shuttle.issue(.redirect, "portal") }
        // URLSession can strip fragments from the response URL. The redirect's
        // Location preserves the portal's client-side parameters.
        return PortalLanding(url: delegate.landingURL ?? url, portal: portal)
    }

    private func readSchedule(
        from portal: CampusShuttlePortal, using session: URLSession, landing: PortalLanding? = nil
    ) async throws -> CampusShuttleSchedule {
        var login = makeRequest(path: "tryLoginUserInfo", method: "POST", portal: portal, using: session)
        login.setValue("ly-upp", forHTTPHeaderField: "gatewayAppId")
        login.setValue("application/x-www-form-urlencoded;charset=utf-8", forHTTPHeaderField: "Content-Type")
        login.setValue(portal.origin, forHTTPHeaderField: "Origin")
        let token = session.configuration.httpCookieStorage?.cookies(for: portal.baseURL)?
            .first(where: { $0.name == "tokenId" }).map { $0.value.removingPercentEncoding ?? $0.value }
        login.setValue(landing?.tokenID ?? token, forHTTPHeaderField: "Authorization")
        let profile: PortalProfile = try await fetch(login, from: portal, using: session, stage: .shuttlePortalProfileResponse)
        let cardToken: String? = switch portal {
        case .primary: profile.accessToken
        case .backup:
            [landing?.authorization, profile.tokenID, landing?.tokenID, token].compactMap { $0 }.first { !$0.isEmpty }
        }
        guard !profile.userID.value.isEmpty,
              portal == .primary || cardToken?.isEmpty == false else {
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

        let card: PortalCard = try await fetch(request, from: portal, using: session, stage: .shuttlePortalCardResponse)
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

    private func fetch<Value: Decodable>(
        _ request: URLRequest, from portal: CampusShuttlePortal, using session: URLSession, stage: LoginSessionDiagnostic.Stage
    ) async throws -> Value {
        let (data, response) = try await HTTPTransport().bounded(request, limit: HTTPTransport.pageLimit, using: session, delegate: CampusShuttleRedirectDelegate())
        LoginSessionDiagnostic.record(stage, using: session, response: response, diagnostics: diagnostics)
        guard let http = response as? HTTPURLResponse, let url = http.url,
              portal.contains(url) else { throw WUSTOperation.shuttle.issue(.redirect, "portal") }
        if http.statusCode == 401 || (300..<400).contains(http.statusCode) {
            throw CampusShuttleError.authenticationRequired
        }
        guard http.statusCode == 200 else {
            throw CampusShuttleError.unexpectedStatusCode(http.statusCode)
        }
        if ParsingDiagnostics.shape(data) == .html, case .form = try AuthServerNavigation.loginPage(in: data) {
            try ParsingDiagnostics.inspectPage(data)
            throw CampusShuttleError.authenticationRequired
        }
        let envelope = try WUSTOperation.shuttle.decode(PortalResponse<Value>.self, from: data)
        if [302, 401].contains(envelope.meta.statusCode) { throw CampusShuttleError.authenticationRequired }
        guard envelope.meta.success else { throw CampusShuttleError.rejected(envelope.meta.statusCode) }
        guard let value = envelope.data else { throw WUSTOperation.shuttle.issue(.missing, "data") }
        return value
    }
}

struct PortalLanding {
    let tokenID: String?
    let authorization: String?

    init(url: URL, portal: CampusShuttlePortal) {
        let fragment = portal.contains(url)
            ? URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment
            : nil
        let parts = fragment?.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let items = parts?.dropFirst().first?.split(separator: "&") ?? []
        func value(for key: String) -> String? {
            guard let item = items.first(where: { $0.hasPrefix(key + "=") }),
                  let value = item.dropFirst(key.count + 1).removingPercentEncoding,
                  !value.isEmpty,
                  value.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
            return value
        }
        tokenID = value(for: "tokenId")
        authorization = value(for: "Authorization")
    }
}

final class PortalSSORedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let portal: CampusShuttlePortal
    private let landingLock = NSLock()
    // Delegate callbacks write the landing while the caller reads it after awaiting the request.
    private var redirectLanding: URL?

    var landingURL: URL? { landingLock.withLock { redirectLanding } }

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
        let next = CampusShuttlePortal.secureCallbackRequest(request, from: response) ?? request
        guard permits(next) else { completionHandler(nil); return }
        if let location = response.value(forHTTPHeaderField: "Location"),
           let url = URL(string: location, relativeTo: response.url)?.absoluteURL {
            var landingRequest = next
            landingRequest.url = url
            let landing = CampusShuttlePortal.secureCallbackRequest(landingRequest, from: response)?.url ?? url
            if portal.contains(landing) { landingLock.withLock { redirectLanding = landing } }
        }
        completionHandler(next)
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

struct PortalResponse<Value: Decodable>: Decodable {
    struct Metadata: Decodable {
        let success: Bool
        let statusCode: Int

        private enum CodingKeys: String, CodingKey { case success, statusCode }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            success = try fields.flag(forKey: .success)
            statusCode = try fields.decode(FlexibleInteger.self, forKey: .statusCode).value
        }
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
