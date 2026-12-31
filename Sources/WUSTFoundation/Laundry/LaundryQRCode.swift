import Foundation
/// 扫码、程序选择、建单或启动过程中的错误。
public enum LaundryDeviceStartError: Error, Sendable, Equatable, LocalizedError {
    /// 二维码内容无效，未找到唯一的 NQT、SN 或 IMEI 设备参数。
    case invalidQRCode
    /// 图片中未识别到设备平台二维码。
    case qrCodeNotFound
    /// 图片包含多个不同设备二维码，请只保留目标设备的二维码。
    case ambiguousQRCodes
    /// 图片无法读取或文件过大。
    case invalidImage
    /// 所选设备或模式不匹配，请重新扫码。
    case invalidSelection
    /// 该设备不支持当前支付方式。
    case unsupportedPaymentMethod
    /// 服务器提供了多种支付方式，请先选择。
    case paymentMethodRequired
    /// 预支付参数无效。订单可能已创建，请先检查订单状态。
    case invalidPaymentResponse
    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidQRCode: "二维码内容无效，未找到唯一的 NQT、SN 或 IMEI 设备参数。"
        case .qrCodeNotFound: "图片中未识别到设备平台二维码。"
        case .ambiguousQRCodes: "图片包含多个不同设备二维码，请只保留目标设备的二维码。"
        case .invalidImage: "图片无法读取或文件过大。"
        case .invalidSelection: "所选设备或模式不匹配，请重新扫码。"
        case .unsupportedPaymentMethod: "该设备不支持当前支付方式。"
        case .paymentMethodRequired: "服务器提供了多种支付方式，请先选择。"
        case .invalidPaymentResponse: "预支付参数无效。订单可能已创建，请先检查订单状态。"
        }
    }
}
/// 从扫码文本中提取的设备标识及其编码形式。
public struct LaundryQRCode: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// 扫码文本提供的设备标识类型。
    public enum Kind: String, Sendable {
        /// 设备二维码中的 NQT 参数。
        case nqt = "NQT"
        /// 按序列号识别设备。
        case serialNumber = "SN"
        /// 设备的移动通信标识。
        case imei = "IMEI"
    }
    /// 当前记录所属的业务类型。
    public let kind: Kind
    /// 保留原始语义的字段值。
    public let value: String
    /// 仅在二维码使用 NQT 格式时可用的设备参数。
    public var nqt: String? { kind == .nqt ? value : nil }
    /// 仅展示类型或脱敏摘要，不输出凭证内容。
    public var description: String { "LaundryQRCode" }
    /// 供调试器展示的文本表示。
    public var debugDescription: String { description }
    /// 检查扫码内容并提取服务可用的设备标识。
    public init(scannedText: String) throws {
        let text = scannedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 16_384,
              let components = URLComponents(string: text), components.scheme != nil,
              let matches = components.queryItems?.filter({ Kind(rawValue: $0.name) != nil }),
              matches.count == 1, let kind = Kind(rawValue: matches[0].name), let value = matches[0].value else {
            throw LaundryDeviceStartError.invalidQRCode
        }
        try self.init(kind: kind, value: value)
    }
    /// 以已提取的 nqt 字段构造设备标识，内容无效时抛出错误。
    public init(nqt: String) throws {
        try self.init(kind: .nqt, value: nqt)
    }
    private init(kind: Kind, value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= 4_096, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw LaundryDeviceStartError.invalidQRCode
        }
        self.kind = kind
        self.value = value
    }
}
/// 从图片查找设备二维码并检查是否唯一。
public struct LaundryQRCodeReader: Sendable {
    /// 创建用于检查图片中设备二维码的读取器。
    public init() {}
    /// 读取图片中可识别的二维码内容，保留多个候选。
    public func payloads(imageData: Data) throws -> [String] {
        do { return try payloadsCore(imageData: imageData) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func payloadsCore(imageData: Data) throws -> [String] {
        do { return try QRCodeImage.payloads(in: imageData) }
        catch { throw LaundryDeviceStartError.invalidImage }
    }
    /// 读取唯一可用的设备二维码，候选冲突时抛出错误。
    public func read(imageData: Data) throws -> LaundryQRCode {
        do { return try readCore(imageData: imageData) }
        catch { throw WUSTOperation.deviceRead.outward(error) }
    }

    func readCore(imageData: Data) throws -> LaundryQRCode {
        let codes = Set(try payloads(imageData: imageData).compactMap { try? LaundryQRCode(scannedText: $0) })
        guard !codes.isEmpty else { throw LaundryDeviceStartError.qrCodeNotFound }
        guard codes.count == 1, let code = codes.first else { throw LaundryDeviceStartError.ambiguousQRCodes }
        return code
    }
}
