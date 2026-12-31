import Foundation

/// 使用学工会话读取第二课堂成绩。
public struct SecondClassService: Sendable {
    private static let baseURL = URL(string: "https://xg.wust.edu.cn/xsfw/sys/dektapp/")!
    static let entryURL = baseURL.appendingPathComponent("*default/index.do")

    /// 创建通过学工会话读取第二课堂成绩的服务。
    public init() {}

    /// 读取第二课堂成绩单。保留服务端课程类别与十进制学分。
    public func fetchTranscript(using session: URLSession) async throws -> SecondClassTranscript {
        do { return try await fetchTranscriptCore(using: session) }
        catch { throw WUSTOperation.secondClassTranscript.outward(error) }
    }

    func fetchTranscriptCore(using session: URLSession) async throws -> SecondClassTranscript {
        do { return try await readTranscript(using: session) }
        catch SecondClassError.authenticationRequired {
            try Task.checkCancellation()
            try await establishSession(using: session)
            return try await readTranscript(using: session)
        }
    }

    private func establishSession(using session: URLSession) async throws {
        var request = URLRequest(url: Self.entryURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 30
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await HTTPTransport().bounded(request, limit: 4_000_000, using: session, delegate: SecondClassSSORedirectDelegate())
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            throw WUSTOperation.secondClassTranscript.issue(.unexpectedContent, "http")
        }
        guard url.scheme == "https", (url.port ?? 443) == 443, url.user == nil, url.password == nil,
              !(300..<400).contains(http.statusCode) else { throw SecondClassError.unexpectedRedirect }
        if http.statusCode == 401 { throw SecondClassError.authenticationRequired }
        guard http.statusCode == 200 else { throw SecondClassError.unexpectedStatusCode(http.statusCode) }
        try ParsingDiagnostics.inspectPage(data)
        if url.host == "atrust.wust.edu.cn" || AuthServerReAuthService.isView(url) ||
            AuthServerNavigation.targets(in: data, relativeTo: url).contains(where: \.requiresGatewayVerification) {
            throw SecondClassError.verificationRequired
        }
        if url.host == "auth.wust.edu.cn" {
            switch try AuthServerNavigation.loginPage(in: data) {
            case .form where url.path == "/authserver/login": throw SecondClassError.loginForm
            case .unregistered: throw SecondClassError.casServiceNotRegistered
            default: throw WUSTOperation.secondClassTranscript.issue(.unexpectedContent, "loginPage")
            }
        }
        guard Self.isStudentAffairsURL(url), url.path == Self.entryURL.path else {
            throw SecondClassError.unexpectedRedirect
        }
        // Only the subsequent authenticated JSON requests prove the application session is usable.
    }

    private func readTranscript(using session: URLSession) async throws -> SecondClassTranscript {
        try await initializeApplication(using: session)
        let grades: SecondClassGrades = try await fetch("getCj.do", using: session)
        let summary: SecondClassSummary = try await fetch("getSzfzpj.do", using: session)
        return SecondClassTranscript(
            categories: grades.cj.compactMap(\.category),
            earnedCredits: summary.ZXF.value,
            evaluation: summary.PJ
        )
    }

    private func initializeApplication(using session: URLSession) async throws {
        var components = URLComponents(
            string: "https://xg.wust.edu.cn/xsfw/sys/swpubapp/indexmenu/getAppConfig.do"
        )!
        components.queryItems = [
            URLQueryItem(name: "appId", value: "5446046383738452"),
            URLQueryItem(name: "appName", value: "dektapp")
        ]
        let data = try await fetchData(makeRequest(url: components.url!), using: session)
        let configuration = try WUSTOperation.secondClassTranscript.object(data)
        guard let modules = configuration["MODULES"], !(modules is NSNull) else {
            throw WUSTOperation.secondClassTranscript.badField(configuration["MODULES"], "MODULES", expected: [Any].self)
        }
    }

    private func fetch<Value: Decodable>(_ action: String, using session: URLSession) async throws -> Value {
        let url = Self.baseURL.appendingPathComponent("modules/cjdcxManage/" + action)
        let data = try await fetchData(makeRequest(url: url), using: session)
        do {
            return try JSONDecoder().decode(SecondClassResponse<Value>.self, from: data).data
        } catch let error as SecondClassError {
            throw error
        } catch {
            throw WUSTOperation.secondClassTranscript.failure(for: error, diagnosticID: ParsingDiagnostics.trace?.id ?? UUID())
        }
    }

    private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.httpBody = Data()
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.entryURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("https://xg.wust.edu.cn", forHTTPHeaderField: "Origin")
        return request
    }

    private func fetchData(_ request: URLRequest, using session: URLSession) async throws -> Data {
        let (data, response) = try await HTTPTransport().bounded(
            request, limit: 4_000_000, using: session, delegate: SecondClassRedirectDelegate()
        )
        guard let http = response as? HTTPURLResponse, let finalURL = http.url else {
            throw WUSTOperation.secondClassTranscript.issue(.unexpectedContent, "http")
        }
        if http.statusCode == 401 { throw SecondClassError.authenticationRequired }
        if (300..<400).contains(http.statusCode) {
            guard let location = http.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: location, relativeTo: finalURL)?.absoluteURL,
                  PersonalCenterService.allowed(target), target.path == "/authserver/login" else {
                throw SecondClassError.unexpectedRedirect
            }
            throw SecondClassError.authenticationRequired
        }
        guard http.statusCode == 200 else { throw SecondClassError.unexpectedStatusCode(http.statusCode) }
        try ParsingDiagnostics.inspectPage(data)
        if ParsingDiagnostics.shape(data) == .html,
           case .form = try AuthServerNavigation.loginPage(in: data) { throw SecondClassError.authenticationRequired }
        try ParsingDiagnostics.validate(data, expecting: .json)
        guard Self.isStudentAffairsURL(finalURL), finalURL.path == request.url?.path else {
            throw SecondClassError.unexpectedRedirect
        }
        return data
    }

    fileprivate static func isStudentAffairsURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "xg.wust.edu.cn" && (url.port ?? 443) == 443 &&
            url.user == nil && url.password == nil
    }
}

final class SecondClassSSORedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func permits(_ request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil,
              ["auth.wust.edu.cn", "xg.wust.edu.cn", "atrust.wust.edu.cn"].contains(url.host ?? ""),
              request.httpMethod == "GET" || request.httpMethod == "HEAD",
              request.httpBody == nil, request.httpBodyStream == nil else { return false }
        return true
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(permits(request) ? request : nil)
    }
}

private final class SecondClassRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct SecondClassResponse<Value: Decodable>: Decodable {
    let data: Value

    private enum CodingKeys: String, CodingKey { case code, data }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let code: String
        if let text = try? container.decode(String.self, forKey: .code) {
            code = text
        } else {
            code = String(try container.decode(Int.self, forKey: .code))
        }
        guard code == "0" else { throw SecondClassError.rejected(code) }
        data = try container.decode(Value.self, forKey: .data)
    }
}

struct SecondClassGrades: Decodable {
    let cj: [SecondClassGrade]
}

struct SecondClassGrade: Decodable {
    let MKDM: String
    let NR: String
    let XF: SecondClassNumber
    let YXXF: SecondClassNumber
    let BXXF: SecondClassNumber
    let XXXF: SecondClassNumber
    let bxyxxf: SecondClassNumber
    let xxyxxfR: SecondClassNumber

    var category: SecondClassCreditCategory? {
        let requirements = [
            SecondClassCreditRequirement(kind: .required, requiredCredits: BXXF.value, earnedCredits: bxyxxf.value),
            SecondClassCreditRequirement(kind: .elective, requiredCredits: XXXF.value, earnedCredits: xxyxxfR.value)
        ].filter { $0.requiredCredits > 0 }
        guard !requirements.isEmpty else { return nil }
        return SecondClassCreditCategory(
            id: MKDM, name: NR, requiredCredits: XF.value, earnedCredits: YXXF.value, requirements: requirements
        )
    }
}

private struct SecondClassSummary: Decodable {
    let ZXF: SecondClassNumber
    let PJ: String
}

struct SecondClassNumber: Decodable {
    let value: Decimal

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            guard let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
                  text.range(of: #"\A[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil else {
                throw WUSTOperation.secondClassTranscript.issue(.format, "credits")
            }
            value = number
        } else {
            value = try container.decode(Decimal.self)
        }
        guard !value.isNaN, value >= 0 else { throw WUSTOperation.secondClassTranscript.issue(.inconsistent, "credits") }
    }
}
