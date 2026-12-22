import Foundation
import Security

/// One encoder per refresh. The bootstrap endpoint never receives account cookies.
actor ZHSListEncoder {
    enum Service: Int, Sendable { case directory = 13, shared = 3 }

    private struct Reply: Decodable {
        struct Payload: Decodable { let sl: String }
        let rt: Payload
    }

    private struct Context: Decodable {
        let cKey: String
        let module: Int
        enum CodingKeys: String, CodingKey { case cKey, module }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            cKey = try fields.decode(String.self, forKey: .cKey)
            if let value = try? fields.decode(Int.self, forKey: .module) { module = value }
            else if let value = Int(try fields.decode(String.self, forKey: .module)) { module = value }
            else { throw ZhihuishuListFailure.invalid }
        }
    }

    private let session: URLSession
    private var contexts: [Service: Task<Data, Error>] = [:]

    init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    deinit { session.invalidateAndCancel() }

    // Public verification key from the site's list encoder, represented as PKCS#1 DER.
    private static func publicKey() throws -> SecKey {
        let der = Data(base64Encoded: "MIGJAoGBAKB9makuk8SkQVEoF75mNYlSM977uqDukapx83ePZ6AnwfaasrBoSpkSc+emLY7eE3wdHJoWjMM6nyDBmJh+IhmNbLQmv8U0CKIpiHlurQawSf6J4yZHImD/6LWuqLOG8Je8V2t0aEVPDkQHBOmwZ3B7W612Wu8glQAVaP1iHiptAgMBAAE=")!
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(der as CFData, attributes, nil) else { throw ZhihuishuListFailure.invalid }
        return key
    }

    static func request(_ service: Service) throws -> URLRequest {
        let payload = try JSONEncoder().encode(["module": service.rawValue])
        guard let encrypted = SecKeyCreateEncryptedData(try publicKey(), .rsaEncryptionPKCS1, payload as CFData, nil) as Data?
        else { throw ZhihuishuListFailure.invalid }
        var parts = URLComponents(string: "https://appcomm-user.zhihuishu.com/app-commserv-user/c/has")!
        parts.percentEncodedQuery = "uid=" + encrypted.base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        var request = URLRequest(url: parts.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpShouldHandleCookies = false
        request.setValue(ZhihuishuSchoolSession.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://onlineweb.zhihuishu.com", forHTTPHeaderField: "Origin")
        request.setValue("https://onlineweb.zhihuishu.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        return request
    }

    // The provider returns a type-1 PKCS#1 block containing JSON, not a digest.
    // Accept only a complete canonical block for the requested module.
    static func context(_ data: Data, service: Service) throws -> Data {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let key = try publicKey()
        guard let encoded = Data(base64Encoded: reply.rt.sl), encoded.count == SecKeyGetBlockSize(key),
              let block = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, encoded as CFData, nil) as Data?,
              block.count == SecKeyGetBlockSize(key), block.starts(with: [0, 1]),
              let end = block.dropFirst(2).firstIndex(where: { $0 != 0xff }),
              end >= 10, block[end] == 0 else { throw ZhihuishuListFailure.invalid }
        let fields = try JSONDecoder().decode(Context.self, from: block.suffix(from: end + 1))
        guard fields.module == service.rawValue, fields.cKey.utf8.count == 16 else { throw ZhihuishuListFailure.invalid }
        return Data(fields.cKey.utf8)
    }

    func encode(_ parameters: [String: Int], service: Service) async throws -> String {
        try Task.checkCancellation()
        let task: Task<Data, Error>
        if let existing = contexts[service] { task = existing }
        else {
            task = Task { [session] in
                let request = try Self.request(service)
                let (data, _) = try await HTTPTransport().bounded(request, limit: 16384, using: session,
                                                                 delegate: ZHSListRedirectPolicy()) { response in
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          http.url == request.url else { throw ZhihuishuListFailure.http }
                }
                return try Self.context(data, service: service)
            }
            contexts[service] = task
        }
        let key = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        return try Self.seal(parameters, key: key)
    }

    static func seal(_ parameters: [String: Int], key: Data) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try ZhihuishuSchoolSession.encrypt(encoder.encode(parameters), key: Array(key), iv: Array("1g3qqdh4jvbskb9x".utf8))
    }
}
