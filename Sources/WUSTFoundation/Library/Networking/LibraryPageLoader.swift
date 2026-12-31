import Foundation

struct LibraryPageLoader: Sendable {
    func fetch(
        _ request: URLRequest, using session: URLSession, followsRedirects: Bool = false
    ) async throws -> Data {
        let response: HTTPResponse
        do {
            response = try await HTTPTransport().send(request, using: session, replay: .readOnly,
                                                      redirect: followsRedirects ? .follow : .reject)
        } catch HTTPError.responseTooLarge {
            throw WUSTOperation.libraryPage.issue(.tooLarge, "response")
        } catch HTTPError.unexpectedRedirect {
            throw LibraryError.unexpectedRedirect
        }
        return try validatedData(response, for: request, followsRedirects: followsRedirects)
    }

    func validatedData(_ response: HTTPResponse, for request: URLRequest, followsRedirects: Bool = false) throws -> Data {
        guard let requestedURL = request.url else { throw WUSTOperation.libraryPage.issue(.missing, "requestURL") }
        let httpResponse = response.http
        let finalURL = response.url
        let data = response.data
        if !followsRedirects, (300..<400).contains(httpResponse.statusCode) {
            guard let location = httpResponse.value(forHTTPHeaderField: "Location"),
                  let destination = URL(string: location, relativeTo: requestedURL)?.absoluteURL,
                  let target = AuthServerNavigation.target(for: destination) else { throw LibraryError.unexpectedRedirect }
            if target.requiresGatewayVerification { throw WUSTOperation.libraryPage.issue(.gateway, "redirect") }
            guard target.requiresLogin else { throw LibraryError.unexpectedRedirect }
            throw LibraryError.authenticationRequired
        }
        if try response.landedOnSchoolLogin() || httpResponse.statusCode == 401 {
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
        // Some successful JSON responses are labelled text/html by the portal.
        let payload = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data(data.dropFirst(3)) : data
        do { try ParsingDiagnostics.validate(payload, expecting: .json) }
        catch WUSTFailureReason.loginPage { throw LibraryError.authenticationRequired }
        catch let reason as WUSTFailureReason { throw WUSTOperation.libraryPage.issue(reason, "response") }
        return payload
    }
}
