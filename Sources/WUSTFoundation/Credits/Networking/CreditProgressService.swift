import Foundation

public struct CreditProgressService: Sendable {
    public init() {}

    public func fetchCreditProgress(cookie: String, using session: URLSession,
                                    includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        do { return try await fetchCreditProgressCore(cookie: cookie, using: session, includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories) }
        catch { throw WUSTOperation.credits.outward(error) }
    }

    func fetchCreditProgressCore(cookie: String, using session: URLSession,
                                    includeAllGeneralElectives: Bool = false, includeAllCourseCategories: Bool = false) async throws -> CreditProgress {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CreditProgressError.authenticationRequired
        }
        guard let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/xxwcqk/xxwcqk_idxOnzh.do") else {
            throw CreditProgressError.invalidURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, let finalURL = response.url else {
            throw WUSTOperation.credits.issue(.unexpectedContent, "http")
        }
        if response.statusCode == 401 || ["auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(finalURL.host ?? "") {
            throw CreditProgressError.authenticationRequired
        }
        guard response.statusCode == 200 else { throw CreditProgressError.unexpectedStatusCode(response.statusCode) }
        guard finalURL.scheme == url.scheme, finalURL.host == url.host,
              finalURL.port == url.port, finalURL.path == url.path else {
            throw CreditProgressError.unexpectedRedirect
        }
        if AuthServerNavigation.redirectsToAuthentication(data: data, url: finalURL) {
            throw CreditProgressError.authenticationRequired
        }
        guard let html = String(data: data, encoding: .utf8) else { throw CreditProgressError.invalidEncoding }
        return try CreditProgressParser().parse(from: html, includeAllGeneralElectives: includeAllGeneralElectives, includeAllCourseCategories: includeAllCourseCategories)
    }
}
