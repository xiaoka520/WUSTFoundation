import Foundation

struct LibraryPageLoader: Sendable {
    func fetch(
        _ request: URLRequest, using session: URLSession, followsRedirects: Bool = false
    ) async throws -> Data {
        let response: HTTPResponse
        do {
            response = try await HTTPTransport().send(request, using: session, replay: .readOnly,
                                                      redirect: followsRedirects ? .follow : .reject)
        } catch is HTTPError { throw WUSTOperation.libraryPage.issue(.unexpectedContent, "http") }
        guard let requestedURL = request.url else { throw WUSTOperation.libraryPage.issue(.missing, "requestURL") }
        let httpResponse = response.http
        let finalURL = response.url
        let data = response.data
        if httpResponse.statusCode == 401 ||
            (!followsRedirects && (300..<400).contains(httpResponse.statusCode)) ||
            finalURL.host == "auth.wust.edu.cn" {
            throw LibraryError.authenticationRequired
        }
        guard httpResponse.statusCode == 200 else {
            throw LibraryError.unexpectedStatusCode(httpResponse.statusCode)
        }
        guard finalURL.scheme == requestedURL.scheme,
              finalURL.host == requestedURL.host,
              (finalURL.port ?? 443) == (requestedURL.port ?? 443) else {
            throw LibraryError.unexpectedRedirect
        }
        if httpResponse.mimeType == "text/html" { throw LibraryError.authenticationRequired }
        return data
    }
}
