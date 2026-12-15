import Foundation

/// A single challenge, bound to the URLSession that fetched it.
public struct SliderCaptcha: Decodable, Sendable {
    public let bigImage: String
    public let smallImage: String
    public let tagWidth: Int
    public let yHeight: Int

    public init(bigImage: String, smallImage: String, tagWidth: Int, yHeight: Int) {
        self.bigImage = bigImage
        self.smallImage = smallImage
        self.tagWidth = tagWidth
        self.yHeight = yHeight
    }

    func imageData() throws -> (background: Data, piece: Data) {
        guard let background = Data(base64Encoded: bigImage),
              let piece = Data(base64Encoded: smallImage),
              !background.isEmpty, piece.count > 16,
              background.count <= 8_000_000, piece.count <= 8_000_000 else {
            throw SliderCaptchaError.invalidImage
        }
        return (background, piece)
    }
}

public enum SliderCaptchaError: Error, Sendable, Equatable, LocalizedError {
    case invalidImage
    case invalidGeometry
    case noReliableMatch
    /// Consecutive unreliable challenges exhausted the independent image-refresh budget.
    case challengeRefreshLimitExceeded(Int)
    case encryptionFailed
    case invalidResponse
    case unexpectedStatusCode(Int)
    case rejected(Int)
    case invalidAttempts

    public var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取滑块验证图片。"
        case .invalidGeometry: "滑块图片尺寸或位置无效。"
        case .noReliableMatch: "无法确定滑块位置，请尝试手动验证。"
        case .challengeRefreshLimitExceeded(let count): "滑块验证码刷新已达上限（\(count) 次）。"
        case .encryptionFailed: "滑块验证数据加密失败。"
        case .invalidResponse: "无法识别滑块验证响应。"
        case .unexpectedStatusCode(let status): "滑块验证请求失败（HTTP \(status)）。"
        case .rejected(let code): "滑块验证未通过（业务码 \(code)）。"
        case .invalidAttempts: "滑块验证尝试次数无效。"
        }
    }
}

/// Pixel displacement is in original-image coordinates; moveLength is in widget coordinates.
public struct SliderCaptchaSolution: Sendable {
    public let pixelOffset: Int
    public let confidence: Double
    public let canvasLength: Int
    public let moveLength: Double
}
