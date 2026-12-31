import Foundation
/// 洗衣服务的账号凭证和验证时间，应按账号隔离保存。
public struct LaundryCredential: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// 所属平台的用户标识。
    public let userID: String
    /// 首次成功验证的时间。
    public let firstVerifiedAt: Date
    /// 最近一次成功验证的时间。
    public let lastVerifiedAt: Date
    let token: String
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "LaundryCredential" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
}
