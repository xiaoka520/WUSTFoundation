import CryptoKit
import Foundation

/// Request profile observed in Night-stars-1/wash at ffc25d25; separate from existing web queries.
enum LaundryAppSignature {
    static func headers(token: String, path: String, timestampMilliseconds: Int64) -> [String: String] {
        let channel = "android_app"
        let version = "1.60.3"
        let secret = "nFU9pbG8YQoAe1kFh+E7eyrdlSLglwEJeA0wwHB1j5o="
        let timestamp = String(timestampMilliseconds)
        let material = "appSecret=\(secret)&channel=\(channel)&timestamp=\(timestamp)&token=\(token)&version=\(version)&\(path)"
        let sign = SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
        return ["Authorization": token, "Version": version, "channel": channel,
                "timestamp": timestamp, "sign": sign]
    }
}
