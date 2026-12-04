import Foundation

public enum StudentInfoServiceError: Error {
    case invalidResponse
    case unexpectedStatusCode(Int)
    case invalidEncoding
    case invalidURL
}

public struct StudentInfoService {
    
    public init() {}
    
    func makeRequest(url: URL, cookie: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        return request
    }

    func fetchHTML(url: URL, cookie: String, using session: URLSession, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> String {
        let request = makeRequest(url: url, cookie: cookie)
        LoginSessionDiagnostic.record(.studentInfoRequest, using: session, url: url, diagnostics: diagnostics)
        do {
            let response = try await HTTPTransport().send(request, using: session, replay: .readOnly)
            LoginSessionDiagnostic.record(.studentInfoResponse, using: session, response: response.http, diagnostics: diagnostics)
            try response.validate(requestedURL: url)
            return try response.text()
        } catch let error as HTTPError {
            switch error {
            case .unacceptableStatus(let code): throw StudentInfoServiceError.unexpectedStatusCode(code)
            case .invalidEncoding: throw StudentInfoServiceError.invalidEncoding
            default: throw StudentInfoServiceError.invalidResponse
            }
        }
    }
    
    public func fetchStudentInfo(cookie: String, using session: URLSession, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil) async throws -> StudentInfo {
        guard let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/grxx/xsxx") else {
            throw StudentInfoServiceError.invalidURL
        }
        let html = try await fetchHTML(
            url: url,
            cookie: cookie,
            using: session, diagnostics: diagnostics
        )
        return try StudentInfoParser().parse(from: html)
    }
}
