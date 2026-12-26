import Foundation
import JavaScriptCore
import Security

/// Only the bundled math library runs here. No DOM, remote scripts or network APIs.
struct CampusCardCipher {
    private let api: JSValue

    init() throws {
        guard let context = JSContext(),
              let url = Bundle.module.url(forResource: "CampusCrypto", withExtension: "js") else {
            throw CampusCardError.invalidResponse
        }
        let random: @convention(block) (Int) -> [UInt8]? = { count in
            guard (1...65536).contains(count) else { return nil }
            var bytes = [UInt8](repeating: 0, count: count)
            guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
            return bytes
        }
        context.setObject(random, forKeyedSubscript: "secureBytes" as NSString)
        context.evaluateScript("""
        globalThis.crypto = {getRandomValues(a) {
            const bytes = secureBytes(a.length);
            if (!bytes || bytes.length !== a.length) throw Error('random');
            a.set(bytes);
            return a;
        }};
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        guard let api = context.objectForKeyedSubscript("CardCrypto"), !api.isUndefined else {
            throw CampusCardError.invalidResponse
        }
        self.api = api
    }

    func unwrap(_ base64: String) throws -> Data {
        guard let bytes = Data(base64Encoded: base64), !bytes.isEmpty, bytes.count.isMultiple(of: 16),
              let result = api.invokeMethod("unwrap", withArguments: [Array(bytes)])?.toArray() as? [UInt8] else {
            throw CampusCardError.invalidResponse
        }
        return Data(result)
    }

    func seal(_ payload: Data, publicKey: String) throws -> String {
        guard let key = String(data: try unwrap(publicKey), encoding: .utf8),
              let result = api.invokeMethod("seal", withArguments: [Array(payload), key]),
              result.isString, let hex = result.toString(), hex.count == (96 + payload.count) * 2,
              hex.allSatisfy(\.isHexDigit) else { throw CampusCardError.invalidResponse }
        return hex
    }
}
