import Foundation

/// Optional numeric diagnostics. Never includes challenge images, keys, credentials or cookie values.
public enum SliderCaptchaDiagnostic: Sendable {
    /// 滑块诊断事件所对应的请求阶段。
    public enum Phase: String, Sendable {
        /// 准备验证会话。
        case session
        /// 加载验证图像。
        case fetch
        /// 解码验证图像。
        case decode
        /// 匹配验证码图像。
        case matching
        /// 准备本次验证所需的数据。
        case preparing
        /// 等待当前步骤完成。
        case waiting
        /// 提交校验并等待结果。
        case verification
    }
    /// 当前验证码处理阶段。
    case phase(Phase)
    /// 记录请求接口和会话中的凭据数量。
    case request(endpoint: String, cookieCount: Int)
    /// 本次请求使用的配置名称。
    case requestProfile(name: String)
    /// 记录接口、状态码、主机匹配情况及凭据数量。
    case httpResponse(endpoint: String, status: Int, expectedHost: Bool, cookieCount: Int)
    /// 记录背景图、小图字节数及匹配位置参数。
    case challenge(backgroundBytes: Int, pieceBytes: Int, tagWidth: Int, yHeight: Int)
    /// 识别得到的像素偏移、移动距离和置信度。
    case match(pixelOffset: Int, moveLength: Double, confidence: Double)
    /// 匹配候选的像素偏移与前两名得分。
    case candidates(pixelOffset: Int, bestScore: Double, alternativeScore: Double)
    /// 匹配未达到要求，关联值为拒绝原因。
    case matchingRejected(reason: String)
    /// 记录已弃用的挑战数量和上限。
    case challengeDiscarded(count: Int, limit: Int)
    /// 轨迹点数、持续毫秒数和纵向位置范围。
    case trajectory(points: Int, durationMilliseconds: Int, verticalMin: Double, verticalMax: Double)
    /// 加密前的数值轨迹，不含挑战图片。
    case trajectoryPoints(SliderCaptchaTrace)
    /// 校验返回的业务状态码。
    case result(code: Int)
    /// 验证失败，关联值为失败类别。
    case failure(kind: String)
}
