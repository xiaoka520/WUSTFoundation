import Foundation

/// The exact numeric payload before encryption, without challenge images or session secrets.
public struct SliderCaptchaTrace: Codable, Sendable {
    /// 滑块轨迹中的一个采样点。
    public struct Point: Codable, Sendable {
        /// 采样点横坐标。
        public let a: Double
        /// 采样点纵坐标。
        public let b: Double
        /// 采样时间偏移，单位为毫秒。
        public let c: Int
    }
    /// 轨迹所用画布宽度。
    public let canvasLength: Int
    /// 滑块在画布中的移动距离。
    public let moveLength: Double
    /// 按采样顺序排列的轨迹点。
    public let tracks: [Point]
}
