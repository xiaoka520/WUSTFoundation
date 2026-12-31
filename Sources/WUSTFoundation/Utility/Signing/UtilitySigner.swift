import Foundation

/// 为生活设备请求生成服务端要求的签名。
public enum UtilitySigner {
    /// 使用当前登录参数和毫秒时间戳计算请求签名。
    public static func loginSign(phone: String, authCode: String, openCode: String? = nil,
                                 tsMs: Int64? = nil) -> String {
        var parts = ["authCode=" + authCode]
        if let oc = openCode, !oc.isEmpty { parts.append("openCode=" + oc) }
        parts.append("un=" + phone)
        return OctUtil.sign(params: parts.joined(separator: "&"), path: "/api/v1/acc/login",
                            ident: phone, tsMs: tsMs)
    }
}
