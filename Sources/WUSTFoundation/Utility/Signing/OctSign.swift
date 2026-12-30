import Foundation
enum OctUtil {
    static let apiHost = String(decoding: Data(base64Encoded: "aS5pbGlmZTc5OC5jb20=")!, as: UTF8.self)
    static let keyPrefix = "Ys3yx=j7"
    static let timeStepMs: Int64 = 30_000
    static let signBytes = 16
    static func a(_ value: Any?) -> String {
        let s = stringify(value)
        return String(pad8(s).suffix(8))
    }
    static func b(_ value: Any?) -> String {
        let s = stringify(value)
        if s.count < 8 { return pad8(s) }
        let start = s.index(s.startIndex, offsetBy: (s.count - 8) / 2)
        let end = s.index(start, offsetBy: 8)
        return String(s[start..<end])
    }
    static func c(_ path: Any?) -> String {
        let lower = stringify(path).lowercased()
        var cleaned = ""
        for scalar in lower.unicodeScalars {
            let v = scalar.value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        return String(pad8(cleaned).suffix(8))
    }
    static func f(_ params: Any?) -> String {
        let p = stringify(params)
        if p.isEmpty { return p }
        let items = p.split(separator: "&", omittingEmptySubsequences: false).map(String.init)
        let sorted = items.sorted { lhs, rhs in
            let lk = lhs.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let rk = rhs.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return lk.utf8.lexicographicallyPrecedes(rk.utf8)
        }
        return sorted.joined(separator: "&")
    }
    static func timeValue(tsMs: Int64, localTimeMs: Int64 = 0, serveTimeMs: Int64 = 0) -> Int64 {
        ((tsMs - localTimeMs) + serveTimeMs) / timeStepMs * 30
    }
    static func signRaw(arg2: String, arg3: String, arg4: String, arg5: String) -> String {
        guard arg3.count == 8, arg4.count == 8, arg5.count == 8 else { return "" }
        let key = keyPrefix + arg5 + arg3 + arg4
        return BLAKE3.keyedHashHex(key: key, data: arg2, prefixBytes: signBytes)
    }
    static func sign(params: String = "", path: String = "", ident: String? = nil,
                     token: String? = nil, uid: String? = nil, tsMs: Int64? = nil,
                     localTimeMs: Int64 = 0, serveTimeMs: Int64 = 0) -> String {
        let now = tsMs ?? Int64(Date().timeIntervalSince1970 * 1000)
        let value = timeValue(tsMs: now, localTimeMs: localTimeMs, serveTimeMs: serveTimeMs)
        let strValue = String(value)
        let t = token ?? ""
        let u = uid ?? ""
        let arg3 = b(t.isEmpty ? ident : t)
        let arg4 = c(path)
        let arg5 = a(strValue)
        let arg2: String
        if ident == nil || (ident?.isEmpty ?? true) {
            let tailToken = t.isEmpty ? "" : String(t.suffix(8))
            let tailUid = u.isEmpty ? "" : String(u.suffix(8))
            arg2 = f(params) + strValue + tailToken + tailUid
        } else {
            arg2 = f(params)
        }
        return signRaw(arg2: arg2, arg3: arg3, arg4: arg4, arg5: arg5)
    }
    static func loginSign(phone: String, authCode: String, openCode: String? = nil,
                          tsMs: Int64? = nil, host: String = "https://\(OctUtil.apiHost)") -> [String: String] {
        var parts = ["authCode=" + authCode]
        if let oc = openCode, !oc.isEmpty { parts.append("openCode=" + oc) }
        parts.append("un=" + phone)
        let params = parts.joined(separator: "&")
        let sign = sign(params: params, path: "/api/v1/acc/login", ident: phone, tsMs: tsMs)
        return [
            "url": host + "/api/v1/acc/login?sign=" + sign,
            "sign": sign,
            "params": params,
            "paramsSorted": f(params),
            "timeValue": a(String(OctUtil.timeValue(tsMs: tsMs ?? Int64(Date().timeIntervalSince1970 * 1000)))).description,
        ]
    }
    private static func stringify(_ value: Any?) -> String {
        guard let v = value else { return "" }
        if let s = v as? String { return s }
        if let n = v as? Int64 { return String(n) }
        if let n = v as? Int { return String(n) }
        if let d = v as? Double {
            if d == d.rounded() && abs(d) < 1e15 { return String(format: "%.1f", d) }
            return String(d)
        }
        return String(describing: v)
    }
    private static func pad8(_ s: String) -> String {
        if s.count >= 8 { return s }
        return String(repeating: "0", count: 8 - s.count) + s
    }
}
