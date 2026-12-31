import Foundation

/// A single challenge, bound to the URLSession that fetched it.
public struct SliderCaptcha: Decodable, Sendable {
    /// 验证码背景图。
    public let bigImage: String
    /// 用于匹配缺口的验证码小图。
    public let smallImage: String
    /// 验证码标记区域宽度。
    public let tagWidth: Int
    /// 验证码中匹配区域的纵向位置。
    public let yHeight: Int

    /// 根据背景、拼图及服务端给出的尺寸和纵坐标构造验证题。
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

/// 拼图图像、位置匹配或校验过程中的错误。
public enum SliderCaptchaError: Error, Sendable, Equatable, LocalizedError {
    /// 无法读取滑块验证图片。
    case invalidImage
    /// 滑块图片尺寸或位置无效。
    case invalidGeometry
    /// 无法确定滑块位置，请尝试手动验证。
    case noReliableMatch
    /// 验证码刷新次数达到限制，关联值为当前上限。
    case challengeRefreshLimitExceeded(Int)
    /// 滑块验证数据加密失败。
    case encryptionFailed
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 请求未被接受，关联值为服务返回的业务状态码。
    case rejected(Int)
    /// 滑块验证尝试次数无效。
    case invalidAttempts

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取滑块验证图片。"
        case .invalidGeometry: "滑块图片尺寸或位置无效。"
        case .noReliableMatch: "无法确定滑块位置，请尝试手动验证。"
        case .challengeRefreshLimitExceeded(let count): "滑块验证码刷新已达上限（\(count) 次）。"
        case .encryptionFailed: "滑块验证数据加密失败。"
        case .unexpectedStatusCode(let status): "滑块验证请求失败（HTTP \(status)）。"
        case .rejected(let code): "滑块验证未通过（业务码 \(code)）。"
        case .invalidAttempts: "滑块验证尝试次数无效。"
        }
    }
}

/// Pixel displacement is in original-image coordinates; moveLength is in widget coordinates.
public struct SliderCaptchaSolution: Sendable {
    /// 图像坐标系中识别的像素偏移量。
    public let pixelOffset: Int
    /// 识别模型给出的置信度。
    public let confidence: Double
    /// 轨迹所用画布宽度。
    public let canvasLength: Int
    /// 滑块在画布中的移动距离。
    public let moveLength: Double
}
