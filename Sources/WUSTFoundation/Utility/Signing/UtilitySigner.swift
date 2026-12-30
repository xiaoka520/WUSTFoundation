import Foundation

public enum UtilitySigner {
    public static func loginSign(phone: String, authCode: String, openCode: String? = nil,
                                 tsMs: Int64? = nil) -> String {
        var parts = ["authCode=" + authCode]
        if let oc = openCode, !oc.isEmpty { parts.append("openCode=" + oc) }
        parts.append("un=" + phone)
        return OctUtil.sign(params: parts.joined(separator: "&"), path: "/api/v1/acc/login",
                            ident: phone, tsMs: tsMs)
    }
}
